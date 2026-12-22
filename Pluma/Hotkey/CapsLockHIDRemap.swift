import Foundation
import IOKit.hidsystem

/// A keyboard's `UserKeyMapping`, carried exactly as read: order and
/// duplicates matter, because one source key can have two targets.
typealias CapsKeyTable = [[String: UInt64]]

/// One keyboard HID service.
struct CapsKeyboard: Codable, Equatable, Sendable {
    var id: UInt64
    var name: String
    /// nil when a map exists that cannot be understood. It is never written.
    var table: CapsKeyTable?
}

/// The one seam between Pluma and the HID system.
protocol CapsKeyboardStore: Sendable {
    func keyboards() -> [CapsKeyboard]
    /// - Returns: false when the system rejects the write.
    func setTable(_ table: CapsKeyTable, on id: UInt64) -> Bool
}

/// The real keyboards, through the public `IOHIDServiceClient` API. Unlike
/// `hidutil --matching`, it can address one keyboard at a time.
struct SystemKeyboardStore: CapsKeyboardStore {
    private static var mappingKey: CFString { "UserKeyMapping" as CFString }

    static func isKeyboard(usagePage: Int?, usage: Int?) -> Bool {
        usagePage == 1 && usage == 6
    }

    /// No property is an empty map. Anything that is not a list of numbers is
    /// nil, so it is left alone instead of being rewritten from a partial read.
    static func decode(_ property: Any?) -> CapsKeyTable? {
        guard let property else { return [] }
        guard let entries = property as? [[String: Any]] else { return nil }
        var table: CapsKeyTable = []
        for entry in entries {
            var decoded: [String: UInt64] = [:]
            for (key, value) in entry {
                guard let number = value as? NSNumber else { return nil }
                decoded[key] = number.uint64Value
            }
            table.append(decoded)
        }
        return table
    }

    func keyboards() -> [CapsKeyboard] {
        withKeyboardServices { services in
            services.map { service in
                CapsKeyboard(
                    id: Self.registryID(service),
                    name: IOHIDServiceClientCopyProperty(service, "Product" as CFString) as? String
                        ?? "Keyboard",
                    table: Self.decode(IOHIDServiceClientCopyProperty(service, Self.mappingKey))
                )
            }
        }
    }

    func setTable(_ table: CapsKeyTable, on id: UInt64) -> Bool {
        // A test run must never write the real key map.
        guard !PlumaApp.isRunningTests else { return false }
        return withKeyboardServices { services in
            guard let service = services.first(where: { Self.registryID($0) == id }) else {
                return false
            }
            return IOHIDServiceClientSetProperty(service, Self.mappingKey, table as CFArray)
        }
    }

    private static func registryID(_ service: IOHIDServiceClient) -> UInt64 {
        (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value ?? 0
    }

    private func withKeyboardServices<T>(_ body: ([IOHIDServiceClient]) -> T) -> T {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let all = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
        let keyboards = all.filter {
            Self.isKeyboard(
                usagePage: IOHIDServiceClientCopyProperty($0, "PrimaryUsagePage" as CFString) as? Int,
                usage: IOHIDServiceClientCopyProperty($0, "PrimaryUsage" as CFString) as? Int
            )
        }
        // The services are only valid while their client is.
        return withExtendedLifetime(client) { body(keyboards) }
    }
}

#if DEBUG
/// Keyboards held in a JSON file, so the guardian can be exercised with real
/// processes and no real keyboard.
struct FileKeyboardStore: CapsKeyboardStore {
    let url: URL

    func keyboards() -> [CapsKeyboard] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([CapsKeyboard].self, from: data)) ?? []
    }

    func setTable(_ table: CapsKeyTable, on id: UInt64) -> Bool {
        var all = keyboards()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return false }
        all[index].table = table
        guard let data = try? JSONEncoder().encode(all) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
#endif

/// Aliases Caps Lock → F18 at the HID driver so the OS stops treating Caps as
/// a toggle. Invisible to the user: they still press the Caps Lock key; F18
/// never appears in Settings or shortcut labels.
///
/// The mapping is session-scoped and clears on reboot. Each keyboard has its
/// own table, and Pluma only adds or removes *its* entry in it. Every other
/// entry stays as it was on that keyboard, and a keyboard that needs no change
/// gets no write.
final class CapsLockHIDRemap: @unchecked Sendable {
    static let shared = CapsLockHIDRemap(store: SystemKeyboardStore())

    /// Caps Lock HID usage (keyboard page).
    static let capsLockUsage: UInt64 = 0x7000_00039
    /// F18 — no physical key on Apple keyboards.
    static let f18Usage: UInt64 = 0x7000_0006D
    static let sourceKey = "HIDKeyboardModifierMappingSrc"
    static let destinationKey = "HIDKeyboardModifierMappingDst"
    static let ownEntry = [sourceKey: capsLockUsage, destinationKey: f18Usage]

    /// Consecutive failed writes before a keyboard is left alone, so a keyboard
    /// that refuses cannot cause a write on every poll.
    static let refusalLimit = 3

    struct Presence: Equatable, Sendable {
        /// Some keyboard has our entry.
        var any: Bool
        /// Every keyboard that can take our entry has it.
        var every: Bool
        /// `apply` would write at least one keyboard.
        var needsWrite: Bool
        /// Keyboards that have hit the refusal limit.
        var refused: [String]
    }

    struct ApplyReport: Equatable, Sendable {
        var wrote: Int
        var holding: Int
        var refused: [String]
    }

    struct ClearReport: Equatable, Sendable {
        /// Our entry was on some keyboard before this call.
        var hadOurs: Bool
        var removed: Bool
        /// Keyboards that still have it.
        var remaining: [String]
    }

    private enum Operation: Hashable {
        case apply, clear

        func table(from current: CapsKeyTable) -> CapsKeyTable {
            switch self {
            case .apply: CapsLockHIDRemap.adding(current)
            case .clear: CapsLockHIDRemap.removing(current)
            }
        }
    }

    private struct FailureKey: Hashable {
        var id: UInt64
        var operation: Operation
    }

    private final class Call<Value>: @unchecked Sendable {
        var value: Value?
        var abandoned = false
    }

    private let store: CapsKeyboardStore
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "com.scottlatz.Pluma.keyMap", qos: .userInitiated)
    private let lock = NSLock()
    /// Guarded by `lock`, as are `Call`'s fields and `stalled`.
    private var failures: [FailureKey: Int] = [:]
    private var stalled = 0

    init(store: CapsKeyboardStore, timeout: TimeInterval = 2) {
        self.store = store
        self.timeout = timeout
    }

    // MARK: - One keyboard's table

    static func isOurs(_ entry: [String: UInt64]) -> Bool {
        entry[sourceKey] == capsLockUsage && entry[destinationKey] == f18Usage
    }

    private static func hasOurs(_ keyboard: CapsKeyboard) -> Bool {
        keyboard.table?.contains(where: isOurs) ?? false
    }

    /// Our entry appended if absent; extra copies of it dropped. An existing
    /// Caps mapping to something else is not ours and stays.
    static func adding(_ table: CapsKeyTable) -> CapsKeyTable {
        var found = false
        var result = table.filter { entry in
            guard isOurs(entry) else { return true }
            defer { found = true }
            return !found
        }
        if !found { result.append(ownEntry) }
        return result
    }

    static func removing(_ table: CapsKeyTable) -> CapsKeyTable {
        table.filter { !isOurs($0) }
    }

    // MARK: - All keyboards

    /// Adds our entry to every keyboard that lacks it.
    /// - Throws: when no keyboard ends up holding it because they refused.
    @discardableResult
    func apply() throws -> ApplyReport {
        let report = try bounded { expired in
            let (_, after, wrote) = self.write(.apply, expired: expired)
            return ApplyReport(
                wrote: wrote,
                holding: after.filter(Self.hasOurs).count,
                refused: after.filter { !Self.hasOurs($0) }.map(\.name)
            )
        }
        if report.holding == 0, !report.refused.isEmpty {
            throw CapsLockHIDRemapError.refused(report.refused)
        }
        return report
    }

    /// Removes our entry from every keyboard that has it.
    @discardableResult
    func clear() throws -> ClearReport {
        try bounded { expired in
            let (before, after, wrote) = self.write(.clear, expired: expired)
            return ClearReport(
                hadOurs: before.contains(where: Self.hasOurs),
                removed: wrote > 0,
                remaining: after.filter(Self.hasOurs).map(\.name)
            )
        }
    }

    /// Launch-time recovery. A clean exit removes our entry, so finding it
    /// means the last run died.
    /// - Returns: whether it was left behind (the caller then turns a stranded
    ///   Caps Lock off).
    @discardableResult
    func recoverAtLaunch() -> Bool {
        (try? clear())?.hadOurs ?? false
    }

    func presence() throws -> Presence {
        try bounded { _ in
            let keyboards = self.store.keyboards()
            let open = keyboards.filter { !self.isCapped($0.id, .apply) }
            return Presence(
                any: keyboards.contains(where: Self.hasOurs),
                every: open.allSatisfy { $0.table == nil || Self.hasOurs($0) },
                needsWrite: open.contains { keyboard in
                    keyboard.table.map { Self.adding($0) != $0 } ?? false
                },
                refused: keyboards.filter { keyboard in
                    Self.hasOurs(keyboard)
                        ? self.isCapped(keyboard.id, .clear)
                        : self.isCapped(keyboard.id, .apply)
                }.map(\.name)
            )
        }
    }

    /// Forgets past refusals, so the next call tries those keyboards again.
    func resetRefusals() {
        lock.lock()
        failures = [:]
        lock.unlock()
    }

    /// The writes `apply` and `clear` would make right now. Writes nothing.
    func dryRun() throws -> String {
        try bounded { _ in
            func text(_ table: CapsKeyTable) -> String {
                "[" + table.map {
                    String(
                        format: "0x%llX->0x%llX",
                        $0[Self.sourceKey] ?? 0, $0[Self.destinationKey] ?? 0
                    )
                }.joined(separator: ", ") + "]"
            }
            let keyboards = self.store.keyboards()
            var lines = ["\(keyboards.count) keyboard(s). Nothing is written."]
            for keyboard in keyboards {
                lines.append(String(format: "0x%llX  ", keyboard.id) + keyboard.name)
                guard let table = keyboard.table else {
                    lines.append("  map cannot be read: never written")
                    continue
                }
                lines.append("  now:   " + text(table))
                for (label, operation) in [("apply", Operation.apply), ("clear", .clear)] {
                    let wanted = operation.table(from: table)
                    lines.append("  \(label): " + (wanted == table ? "no write" : "write " + text(wanted)))
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - Writing

    /// Brings each keyboard to what `operation` wants, then reads back.
    ///
    /// The read-back catches a write the system accepted and did not store. A
    /// keyboard filter can still ignore a stored map, which this cannot see.
    private func write(
        _ operation: Operation, expired: () -> Bool
    ) -> (before: [CapsKeyboard], after: [CapsKeyboard], wrote: Int) {
        let before = store.keyboards()
        var sent: [UInt64: CapsKeyTable] = [:]
        var rejected: Set<UInt64> = []
        for keyboard in before {
            guard let table = keyboard.table else { continue }
            let wanted = operation.table(from: table)
            guard wanted != table, !isCapped(keyboard.id, operation) else { continue }
            guard !expired() else { break }
            sent[keyboard.id] = wanted
            if !store.setTable(wanted, on: keyboard.id) { rejected.insert(keyboard.id) }
        }
        guard !sent.isEmpty else { return (before, before, 0) }

        // A keyboard unplugged since the first read is absent here, and so is
        // neither a success nor a failure.
        let after = store.keyboards()
        var wrote = 0
        for keyboard in after {
            guard let wanted = sent[keyboard.id] else { continue }
            if !rejected.contains(keyboard.id), keyboard.table == wanted {
                recordSuccess(keyboard.id)
                wrote += 1
            } else {
                recordFailure(keyboard.id, operation, name: keyboard.name)
            }
        }
        return (before, after, wrote)
    }

    private func isCapped(_ id: UInt64, _ operation: Operation) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return failures[FailureKey(id: id, operation: operation), default: 0] >= Self.refusalLimit
    }

    /// Only *consecutive* failures count: a few lost races spread over weeks
    /// must not switch a healthy keyboard off.
    private func recordSuccess(_ id: UInt64) {
        lock.lock()
        failures[FailureKey(id: id, operation: .apply)] = nil
        failures[FailureKey(id: id, operation: .clear)] = nil
        lock.unlock()
    }

    private func recordFailure(_ id: UInt64, _ operation: Operation, name: String) {
        lock.lock()
        let count = failures[FailureKey(id: id, operation: operation), default: 0] + 1
        failures[FailureKey(id: id, operation: operation)] = count
        lock.unlock()
        DebugLog.log("caps remap: \(name) did not take the write (\(count) of \(Self.refusalLimit))")
    }

    // MARK: - Bound

    /// The system HID calls have no timeout of their own, and this runs on the
    /// main thread at launch, lock and quit. Past the deadline no further
    /// writes are issued, and while one call is still stuck new ones fail at
    /// once instead of queueing behind it.
    private func bounded<Value: Sendable>(
        _ work: @escaping @Sendable (_ expired: () -> Bool) -> Value
    ) throws -> Value {
        lock.lock()
        let isStalled = stalled > 0
        lock.unlock()
        guard !isStalled else { throw CapsLockHIDRemapError.timedOut }

        let call = Call<Value>()
        let done = DispatchSemaphore(value: 0)
        let expired: @Sendable () -> Bool = { [lock] in
            lock.lock()
            defer { lock.unlock() }
            return call.abandoned
        }
        queue.async { [self] in
            if !expired() {
                let value = work(expired)
                lock.lock()
                call.value = value
                lock.unlock()
            }
            lock.lock()
            if call.abandoned { stalled -= 1 }
            lock.unlock()
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)

        lock.lock()
        defer { lock.unlock() }
        guard let value = call.value else {
            call.abandoned = true
            stalled += 1
            throw CapsLockHIDRemapError.timedOut
        }
        return value
    }
}

enum CapsLockHIDRemapError: Error, LocalizedError {
    case timedOut
    case refused([String])

    var errorDescription: String? {
        switch self {
        case .timedOut:
            "The keyboard service didn't respond to the Caps Lock mapping."
        case .refused(let keyboards):
            "\(keyboards.joined(separator: ", ")) didn't accept the Caps Lock mapping. "
                + "Check that pluma is allowed under Input Monitoring in System Settings."
        }
    }
}
