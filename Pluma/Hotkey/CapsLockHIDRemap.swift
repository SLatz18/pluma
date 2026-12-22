import Foundation

/// Aliases Caps Lock → F18 at the HID driver so the OS stops treating Caps as
/// a toggle. Invisible to the user: they still press the Caps Lock key; F18
/// never appears in Settings or shortcut labels.
///
/// Uses `hidutil` (Apple TN2450). Mapping is session-scoped and clears on
/// reboot. We only add/remove *our* Caps→F18 entry — never wipe the user's
/// other remaps (Caps→Esc, etc.).
enum CapsLockHIDRemap {
    // Limit both the read and the write to keyboard services. Other HID
    // services can carry different media-key mappings on the same Mac.
    static let keyboardMatch = #"{"PrimaryUsagePage":1,"PrimaryUsage":6}"#
    static let propertyArguments = ["property", "--matching", keyboardMatch]

    /// Caps Lock HID usage (keyboard page).
    static let capsLockUsage: UInt64 = 0x7000_00039
    /// F18 — no physical key on Apple keyboards.
    static let f18Usage: UInt64 = 0x7000_0006D

    /// Adds pluma's Caps→F18 entry.
    ///
    /// The list written back is always the *distinct* set of mappings (see
    /// `Table`), so a write also repairs a table that earlier runs bloated.
    /// - Returns: JSON for the mapping list *without* pluma's entry — the exact
    ///   state to restore on teardown or crash (see `CapsLockGuardian`).
    @discardableResult
    static func apply() throws -> String {
        var entries = try currentTable().entries
        entries.removeAll { isOurMapping($0) }
        let restoreJSON = try encodeEntries(entries)
        entries.append(ourMapping)
        try setEntries(entries)
        return restoreJSON
    }

    /// Removes only pluma's Caps→F18 mapping. Leaves every other entry alone,
    /// and also collapses duplicates if the table has been bloated.
    static func clearOurMapping() throws {
        let table = try currentTable()
        var entries = table.entries
        let hadOurs = entries.contains(where: isOurMapping)
        entries.removeAll { isOurMapping($0) }
        guard hadOurs || table.isBloated else { return }
        try setEntries(entries)
    }

    /// Launch-time recovery. A clean exit always removes our mapping, so finding
    /// it means the last run died; a bloated table means an earlier build
    /// multiplied it. Both are fixed with one read and at most one write.
    /// - Returns: whether our mapping was left behind (the caller then turns a
    ///   stranded Caps Lock off).
    @discardableResult
    static func recoverAtLaunch() -> Bool {
        guard let table = try? currentTable() else { return false }
        var entries = table.entries
        let hadOurs = entries.contains(where: isOurMapping)
        entries.removeAll { isOurMapping($0) }
        guard hadOurs || table.isBloated else { return false }
        try? setEntries(entries)
        return hadOurs
    }

    static func isOurMappingPresent() -> Bool {
        (try? currentTable().entries.contains(where: isOurMapping)) ?? false
    }

    // MARK: - Private

    struct Entry: Codable, Hashable {
        var HIDKeyboardModifierMappingSrc: UInt64
        var HIDKeyboardModifierMappingDst: UInt64
    }

    private static let ourMapping = Entry(
        HIDKeyboardModifierMappingSrc: capsLockUsage,
        HIDKeyboardModifierMappingDst: f18Usage
    )

    private static func isOurMapping(_ entry: Entry) -> Bool {
        entry.HIDKeyboardModifierMappingSrc == capsLockUsage
            && entry.HIDKeyboardModifierMappingDst == f18Usage
    }

    /// The mapping table as `hidutil` reports it, reduced to distinct entries.
    struct Table: Equatable {
        /// Distinct entries in first-seen order.
        var entries: [Entry]
        /// Entries as printed, duplicates included.
        var rawCount: Int
        /// Some single device's table lists the same mapping more than once:
        /// something wrote duplicates. The same list repeated across devices is
        /// the normal layout and is *not* bloat.
        var isBloated: Bool
    }

    private static func currentTable() throws -> Table {
        let output = try runHidutil(arguments: propertyArguments + ["--get", "UserKeyMapping"])
        return table(fromDump: output)
    }

    /// Parses `hidutil property --get UserKeyMapping` output.
    ///
    /// Internal for testing. Three facts about the real output drive the design:
    ///
    /// - It is **one table per HID service** (153 on a Mac with many devices),
    ///   not one table. Each service normally holds the same list, so a plain
    ///   concatenation is the list × the device count. Writing that back to
    ///   every device (which `--set` does) multiplied the table by ~145 on the
    ///   first write: 220 KB became 31 MB. (The next write would exceed the
    ///   1 MB `ARG_MAX` for `hidutil --set` and fail, which is all that stops
    ///   it compounding.) The old parser then needed 1–3 GB and ~2 s per call
    ///   on that 31 MB table, run on the main thread several times per poll.
    /// - It **does not guarantee key order** — real output lists `Dst` before
    ///   `Src`. Reading the pair positionally once made every poll believe the
    ///   mapping was absent and re-apply it.
    /// - It is OpenStep-style on current macOS and JSON on others, with a
    ///   `RegistryID  Key  Value` header that defeats a real plist parse.
    ///
    /// So this is a single linear byte scan, tolerant of all three forms, that
    /// pairs a `Src` and `Dst` only inside one brace-delimited block and keeps
    /// each distinct pair once. Cost and memory are bounded by the input size
    /// and the number of *distinct* mappings, however bloated the table is.
    static func table(fromDump text: String) -> Table {
        var text = text
        return text.withUTF8 { scan($0) }
    }

    static func entries(fromDump text: String) -> [Entry] {
        table(fromDump: text).entries
    }

    private static let srcKey = Array("HIDKeyboardModifierMappingSrc".utf8)
    private static let dstKey = Array("HIDKeyboardModifierMappingDst".utf8)
    private static let tableKey = Array("UserKeyMapping".utf8)

    private static func scan(_ bytes: UnsafeBufferPointer<UInt8>) -> Table {
        let count = bytes.count
        let keyLength = srcKey.count
        var seen = Set<Entry>()
        var seenInThisTable = Set<Entry>()
        var ordered: [Entry] = []
        var rawCount = 0
        var isBloated = false
        var src: UInt64?
        var dst: UInt64?
        var i = 0
        while i < count {
            let byte = bytes[i]
            if byte == UInt8(ascii: "}") {
                // A block ended: a Src without its Dst must never pair with the
                // next block's Dst.
                src = nil
                dst = nil
            } else if byte == UInt8(ascii: "U"), hasKey(tableKey, in: bytes, at: i) {
                // A new device's table starts (`<registry id>  UserKeyMapping  (`).
                seenInThisTable.removeAll(keepingCapacity: true)
                i += tableKey.count
                continue
            } else if byte == UInt8(ascii: "H"), i + keyLength <= count {
                let isSrc = hasKey(srcKey, in: bytes, at: i)
                if isSrc || hasKey(dstKey, in: bytes, at: i) {
                    let (value, next) = number(in: bytes, from: i + keyLength)
                    i = next
                    if let value {
                        if isSrc { src = value } else { dst = value }
                    }
                    if let s = src, let d = dst {
                        let entry = Entry(
                            HIDKeyboardModifierMappingSrc: s,
                            HIDKeyboardModifierMappingDst: d
                        )
                        rawCount += 1
                        if seen.insert(entry).inserted { ordered.append(entry) }
                        if !seenInThisTable.insert(entry).inserted { isBloated = true }
                        src = nil
                        dst = nil
                    }
                    continue
                }
            }
            i += 1
        }
        return Table(entries: ordered, rawCount: rawCount, isBloated: isBloated)
    }

    private static func hasKey(
        _ key: [UInt8], in bytes: UnsafeBufferPointer<UInt8>, at start: Int
    ) -> Bool {
        // The two mapping keys share a long prefix. Compare the bounded bytes
        // in one call instead of looping over that prefix for every field.
        guard start >= 0, start <= bytes.count - key.count, let base = bytes.baseAddress else {
            return false
        }
        return memcmp(base + start, key, key.count) == 0
    }

    /// Reads the value after a key: skips `=`, `:`, quotes and whitespace, then
    /// a decimal or `0x` hex number. hidutil accepts and echoes both.
    private static func number(
        in bytes: UnsafeBufferPointer<UInt8>, from start: Int
    ) -> (UInt64?, Int) {
        let count = bytes.count
        var i = start
        while i < count, isSeparator(bytes[i]) { i += 1 }
        guard i < count else { return (nil, i) }
        var radix: UInt64 = 10
        if bytes[i] == UInt8(ascii: "0"), i + 1 < count,
           bytes[i + 1] == UInt8(ascii: "x") || bytes[i + 1] == UInt8(ascii: "X") {
            radix = 16
            i += 2
        }
        var value: UInt64 = 0
        var digits = 0
        while i < count, let digit = digitValue(bytes[i], radix: radix) {
            let (scaled, overflow1) = value.multipliedReportingOverflow(by: radix)
            let (sum, overflow2) = scaled.addingReportingOverflow(UInt64(digit))
            if overflow1 || overflow2 { return (nil, i) }
            value = sum
            digits += 1
            i += 1
        }
        return (digits > 0 ? value : nil, i)
    }

    private static func isSeparator(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"),
             UInt8(ascii: "="), UInt8(ascii: ":"), UInt8(ascii: "\""):
            true
        default:
            false
        }
    }

    private static func digitValue(_ byte: UInt8, radix: UInt64) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f") where radix == 16: byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F") where radix == 16: byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    private static func encodeEntries(_ entries: [Entry]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = []
        let data = try encoder.encode(entries)
        guard let json = String(data: data, encoding: .utf8) else {
            throw CapsLockHIDRemapError.hidutilFailed("failed to encode UserKeyMapping")
        }
        return json
    }

    private static func setEntries(_ entries: [Entry]) throws {
        try runHidutil(setJSON: "{\"UserKeyMapping\":\(try encodeEntries(entries))}")
    }

    private static func runHidutil(setJSON: String) throws {
        _ = try runHidutil(arguments: propertyArguments + ["--set", setJSON])
    }

    /// Test seam: stands in for the `hidutil` process.
    nonisolated(unsafe) static var hidutilOverride: (([String]) throws -> String)?

    /// Runs `hidutil` and returns its stdout.
    ///
    /// Both pipes are drained *before* waiting for exit. `hidutil` prints the
    /// whole mapping table (220 KB on a Mac with many keyboards/remaps) for
    /// `--get` and echoes it again for `--set`; a pipe holds ~64 KB, so waiting
    /// first deadlocks — and this runs on the main thread inside
    /// `PlumaApp.init()`, which left the app launched but with no window or menu
    /// bar item, forever.
    private static func runHidutil(arguments: [String]) throws -> String {
        if let hidutilOverride { return try hidutilOverride(arguments) }
        // A test run must never write the real key map.
        if PlumaApp.isRunningTests, arguments.contains("--set") {
            throw CapsLockHIDRemapError.hidutilFailed("write blocked under test")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        // Bound the wait even if the HID service itself stops responding.
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: timeout)
        defer { timeout.cancel() }

        let errorBox = DataBox()
        let errorDrained = DispatchGroup()
        errorDrained.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errorBox.set(stderr.fileHandleForReading.readDataToEndOfFile())
            errorDrained.leave()
        }
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        errorDrained.wait()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let message = String(data: errorBox.value, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw CapsLockHIDRemapError.hidutilFailed(message.isEmpty ? "hidutil failed" : message)
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }

    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        var value: Data { lock.lock(); defer { lock.unlock() }; return data }
        func set(_ newValue: Data) { lock.lock(); data = newValue; lock.unlock() }
    }
}

enum CapsLockHIDRemapError: Error, LocalizedError {
    case hidutilFailed(String)

    var errorDescription: String? {
        switch self {
        case .hidutilFailed(let message):
            message.isEmpty ? "hidutil failed to update Caps Lock mapping" : message
        }
    }
}
