import XCTest
@testable import Pluma

/// Real tables from 2026-12-18, the day a second keyboard was plugged in.
enum RealTables {
    static func table(_ pairs: [(UInt64, UInt64)]) -> CapsKeyTable {
        pairs.map {
            ["HIDKeyboardModifierMappingSrc": $0.0, "HIDKeyboardModifierMappingDst": $0.1]
        }
    }

    static let caps = table([(0x7_0000_0039, 0x7_0000_006D)])

    /// Built-in keyboard without Pluma's entry: four brightness-down -> F19.
    static let builtIn = table([
        (0xC_0000_0070, 0x7_0000_006E), (0xFF_0000_0005, 0x7_0000_006E),
        (0xFF01_0000_0021, 0x7_0000_006E), (0x7_0000_0069, 0x7_0000_006E)
    ])

    /// The table 231 other services carried: 22 entries, 16 distinct, and the
    /// brightness-down sources listed twice with two different targets.
    static let common = table([
        (0xC_0000_00E2, 0x7_0000_0068), (0x7_0000_007F, 0x7_0000_0068),
        (0xC_0000_0070, 0x7_0000_0069), (0xFF_0000_0005, 0x7_0000_0069),
        (0xFF01_0000_0021, 0x7_0000_0069), (0xC_0000_006F, 0x7_0000_006A),
        (0xFF_0000_0004, 0x7_0000_006A), (0xFF01_0000_0020, 0x7_0000_006A),
        (0xC_0000_00E9, 0x7_0000_006B), (0x7_0000_0080, 0x7_0000_006B),
        (0xC_0000_00EA, 0x7_0000_006C), (0x7_0000_0081, 0x7_0000_006C),
        (0xC_0000_00E2, 0x7_0000_0068), (0x7_0000_007F, 0x7_0000_0068),
        (0xC_0000_00E9, 0x7_0000_006B), (0x7_0000_0080, 0x7_0000_006B),
        (0xC_0000_00EA, 0x7_0000_006C), (0x7_0000_0081, 0x7_0000_006C),
        (0xC_0000_0070, 0x7_0000_006E), (0xFF_0000_0005, 0x7_0000_006E),
        (0xFF01_0000_0021, 0x7_0000_006E), (0x7_0000_0069, 0x7_0000_006E)
    ])
}

/// Compact form so a failed comparison is readable.
func describe(_ table: CapsKeyTable?) -> [String] {
    (table ?? []).map {
        String(
            format: "%llX>%llX",
            $0["HIDKeyboardModifierMappingSrc"] ?? 0,
            $0["HIDKeyboardModifierMappingDst"] ?? 0
        )
    }
}

private let builtInID: UInt64 = 0x1_000A_8CCC
private let secondID: UInt64 = 0x1_0029_49DB

private final class FakeKeyboardStore: CapsKeyboardStore, @unchecked Sendable {
    enum Write {
        case accept
        /// The call reports failure.
        case reject
        /// The call reports success and nothing changes.
        case ignore
        /// The keyboard is unplugged as the write lands.
        case vanish
    }

    private let lock = NSLock()
    private var list: [CapsKeyboard]
    private var scripted: [UInt64: [Write]] = [:]
    private var standing: [UInt64: Write] = [:]
    private var attempts: [UInt64] = []
    /// When set, the next write blocks on it.
    var writeGate: DispatchSemaphore?

    init(builtIn: CapsKeyTable?, second: CapsKeyTable?) {
        list = [
            CapsKeyboard(id: builtInID, name: "Built-in", table: builtIn),
            CapsKeyboard(id: secondID, name: "Second", table: second)
        ]
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func keyboards() -> [CapsKeyboard] { locked { list } }

    func setTable(_ table: CapsKeyTable, on id: UInt64) -> Bool {
        let gate = locked { () -> DispatchSemaphore? in
            defer { writeGate = nil }
            return writeGate
        }
        gate?.wait()
        return locked {
            attempts.append(id)
            var queued = scripted[id] ?? []
            let outcome = queued.isEmpty ? standing[id] ?? .accept : queued.removeFirst()
            scripted[id] = queued
            guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
            switch outcome {
            case .accept: list[index].table = table
            case .reject: return false
            case .ignore: break
            case .vanish:
                list.remove(at: index)
                return false
            }
            return true
        }
    }

    func table(_ id: UInt64) -> CapsKeyTable? { locked { list.first { $0.id == id }?.table } }
    func writes(_ id: UInt64) -> Int { locked { attempts.filter { $0 == id }.count } }
    var writeCount: Int { locked { attempts.count } }
    func always(_ outcome: Write, on id: UInt64) { locked { standing[id] = outcome } }
    func next(_ outcomes: [Write], on id: UInt64) { locked { scripted[id] = outcomes } }

    /// Another app, or a new keyboard.
    func put(_ table: CapsKeyTable?, on id: UInt64, name: String = "Other") {
        locked {
            if let index = list.firstIndex(where: { $0.id == id }) {
                list[index].table = table
            } else {
                list.append(CapsKeyboard(id: id, name: name, table: table))
            }
        }
    }
}

/// Pluma may add and remove only its own Caps -> F18 entry, keyboard by keyboard.
final class CapsLockRemapTests: XCTestCase {
    private var fake: FakeKeyboardStore!
    private var remap: CapsLockHIDRemap!

    private func install(builtIn: CapsKeyTable?, second: CapsKeyTable?, timeout: TimeInterval = 2) {
        fake = FakeKeyboardStore(builtIn: builtIn, second: second)
        remap = CapsLockHIDRemap(store: fake, timeout: timeout)
    }

    private func installClean() {
        install(builtIn: RealTables.builtIn, second: RealTables.common)
    }

    private func installApplied() {
        install(
            builtIn: RealTables.builtIn + RealTables.caps,
            second: RealTables.common + RealTables.caps
        )
    }

    private func assertTables(
        builtIn: CapsKeyTable, second: CapsKeyTable,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(describe(fake.table(builtInID)), describe(builtIn), "built-in", file: file, line: line)
        XCTAssertEqual(describe(fake.table(secondID)), describe(second), "second", file: file, line: line)
    }

    // MARK: - Each keyboard keeps its own map

    func testApplyLeavesEveryOtherEntryOnItsOwnKeyboard() throws {
        installClean()
        try remap.apply()
        assertTables(
            builtIn: RealTables.builtIn + RealTables.caps,
            second: RealTables.common + RealTables.caps
        )
    }

    func testClearLeavesEveryOtherEntryOnItsOwnKeyboard() throws {
        installApplied()
        try remap.clear()
        assertTables(builtIn: RealTables.builtIn, second: RealTables.common)
    }

    func testLaunchRecoveryLeavesEveryOtherEntryOnItsOwnKeyboard() {
        installApplied()
        XCTAssertTrue(remap.recoverAtLaunch())
        assertTables(builtIn: RealTables.builtIn, second: RealTables.common)
    }

    func testCrashAfterThirdPartyChangeRemovesOnlyOurEntry() throws {
        installClean()
        try remap.apply()
        let thirdParty = RealTables.table([(0x7_0000_0064, 0x7_0000_0035)])
        fake.put(thirdParty + RealTables.caps, on: secondID)
        // What the armed guardian runs at EOF.
        try remap.clear()
        assertTables(builtIn: RealTables.builtIn, second: thirdParty)
    }

    func testAKeyboardThatNeedsNoChangeGetsNoWrite() throws {
        install(builtIn: RealTables.builtIn + RealTables.caps, second: RealTables.common)
        try remap.apply()
        XCTAssertEqual(fake.writes(builtInID), 0)
        XCTAssertEqual(fake.writes(secondID), 1)
        try remap.apply()
        XCTAssertEqual(fake.writeCount, 1)
        try remap.clear()
        try remap.clear()
        XCTAssertEqual(fake.writeCount, 3)
    }

    func testExtraCopiesOfOurEntryCollapseToOne() throws {
        install(
            builtIn: RealTables.caps + RealTables.builtIn + RealTables.caps,
            second: RealTables.common
        )
        try remap.apply()
        assertTables(
            builtIn: RealTables.caps + RealTables.builtIn,
            second: RealTables.common + RealTables.caps
        )
    }

    /// Pins current behaviour for a keyboard that already maps Caps elsewhere:
    /// that entry stays and ours goes after it.
    func testCapsAlreadyMappedElsewhereIsKeptAndOursAppendedAfter() throws {
        let capsToEscape = RealTables.table([(0x7_0000_0039, 0x7_0000_0029)])
        install(builtIn: capsToEscape, second: [])
        try remap.apply()
        assertTables(builtIn: capsToEscape + RealTables.caps, second: RealTables.caps)
        try remap.clear()
        assertTables(builtIn: capsToEscape, second: [])
    }

    func testAKeyboardWithNoMapGetsOnlyOurEntry() throws {
        install(builtIn: [], second: RealTables.common)
        try remap.apply()
        XCTAssertEqual(describe(fake.table(builtInID)), describe(RealTables.caps))
    }

    func testAMapThatCannotBeReadIsNeverWritten() throws {
        install(builtIn: nil, second: RealTables.common)
        let report = try remap.apply()
        try remap.clear()
        XCTAssertEqual(fake.writes(builtInID), 0)
        XCTAssertEqual(report.refused, ["Built-in"])
    }

    func testAKeyboardAttachedLaterGetsTheEntryWithoutDisturbingTheOthers() throws {
        installClean()
        try remap.apply()
        fake.put(RealTables.common, on: 7)
        XCTAssertFalse(try remap.presence().every)
        try remap.apply()
        XCTAssertEqual(describe(fake.table(7)), describe(RealTables.common + RealTables.caps))
        XCTAssertEqual(fake.writes(builtInID), 1)
        XCTAssertEqual(fake.writes(secondID), 1)
    }

    func testAKeyboardThatVanishesMidWriteIsNotAFailure() throws {
        installClean()
        fake.next([.vanish], on: secondID)
        let report = try remap.apply()
        XCTAssertEqual(report.refused, [])
        XCTAssertEqual(report.holding, 1)
        XCTAssertTrue(try remap.presence().every)
    }

    // MARK: - Refusals

    private func assertLeftAloneAfterThreeAttempts(_ outcome: FakeKeyboardStore.Write) throws {
        installClean()
        fake.always(outcome, on: secondID)
        for _ in 0..<10 { try remap.apply() }
        XCTAssertEqual(fake.writes(secondID), 3)
        let presence = try remap.presence()
        XCTAssertTrue(presence.every, "a capped keyboard must not ask for another apply")
        XCTAssertFalse(presence.needsWrite)
        XCTAssertEqual(presence.refused, ["Second"])
        XCTAssertEqual(describe(fake.table(secondID)), describe(RealTables.common))
    }

    func testARejectedWriteIsRetriedThreeTimesThenLeftAlone() throws {
        try assertLeftAloneAfterThreeAttempts(.reject)
    }

    func testAWriteThatSilentlyDoesNothingIsCaughtByReadingBack() throws {
        try assertLeftAloneAfterThreeAttempts(.ignore)
    }

    func testARefusedClearIsAlsoBoundedAndReported() throws {
        installApplied()
        fake.always(.ignore, on: secondID)
        for _ in 0..<10 {
            XCTAssertEqual(try remap.clear().remaining, ["Second"])
        }
        XCTAssertEqual(fake.writes(secondID), 3)
    }

    func testOnlyConsecutiveFailuresCount() throws {
        installClean()
        fake.next([.reject, .reject, .accept], on: secondID)
        for _ in 0..<3 { try remap.apply() }
        // Another app drops the entry, and the keyboard fails twice more.
        fake.put(RealTables.common, on: secondID)
        fake.next([.reject, .reject], on: secondID)
        try remap.apply()
        try remap.apply()
        XCTAssertTrue(try remap.presence().needsWrite, "still trying")
        try remap.apply()
        XCTAssertEqual(describe(fake.table(secondID)), describe(RealTables.common + RealTables.caps))
    }

    func testResetRefusalsTriesAgain() throws {
        installClean()
        fake.always(.reject, on: secondID)
        for _ in 0..<5 { try remap.apply() }
        remap.resetRefusals()
        fake.always(.accept, on: secondID)
        try remap.apply()
        XCTAssertEqual(describe(fake.table(secondID)), describe(RealTables.common + RealTables.caps))
    }

    func testEveryKeyboardRefusingIsAnError() {
        installClean()
        fake.always(.reject, on: builtInID)
        fake.always(.reject, on: secondID)
        for _ in 0..<5 { XCTAssertThrowsError(try remap.apply()) }
        XCTAssertEqual(fake.writeCount, 6)
    }

    // MARK: - Bound and scope

    func testAStuckWriteTimesOutAndNoFurtherWriteIsIssued() throws {
        install(builtIn: RealTables.builtIn, second: RealTables.common, timeout: 0.2)
        let gate = DispatchSemaphore(value: 0)
        fake.writeGate = gate
        let start = Date()
        XCTAssertThrowsError(try remap.apply())
        XCTAssertThrowsError(try remap.clear(), "fails at once while one call is stuck")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)

        gate.signal()
        let deadline = Date().addingTimeInterval(2)
        while (try? remap.presence()) == nil, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(fake.writes(secondID), 0, "the abandoned call must not go on writing")
    }

    func testDecodingKeepsEveryNumberAndRejectsWhatItCannot() {
        XCTAssertEqual(SystemKeyboardStore.decode(nil), [])
        let property: [[String: Any]] = [["a": NSNumber(value: 1), "b": NSNumber(value: 0x7_0000_0039)]]
        XCTAssertEqual(SystemKeyboardStore.decode(property), [["a": 1, "b": 0x7_0000_0039]])
        XCTAssertNil(SystemKeyboardStore.decode("text"))
        XCTAssertNil(SystemKeyboardStore.decode([["a": "text"]]))
    }

    func testOnlyKeyboardServicesCount() {
        XCTAssertTrue(SystemKeyboardStore.isKeyboard(usagePage: 1, usage: 6))
        XCTAssertFalse(SystemKeyboardStore.isKeyboard(usagePage: 12, usage: 1))
        XCTAssertFalse(SystemKeyboardStore.isKeyboard(usagePage: nil, usage: nil))
    }

    func testTheRealStoreRefusesToWriteUnderTest() {
        XCTAssertFalse(SystemKeyboardStore().setTable([], on: builtInID))
    }

    func testDryRunShowsBothWritesAndMakesNone() throws {
        installClean()
        let text = try remap.dryRun()
        XCTAssertTrue(text.contains("apply: write [0xC00000070->0x70000006E"), text)
        XCTAssertTrue(text.contains("clear: no write"), text)
        XCTAssertEqual(fake.writeCount, 0)
    }

    // MARK: - Guardian, as real processes

    private func storeFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("caps-store-\(UUID().uuidString).json")
        try JSONEncoder().encode([
            CapsKeyboard(id: builtInID, name: "Built-in", table: RealTables.builtIn),
            CapsKeyboard(id: secondID, name: "Second", table: RealTables.common)
        ]).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Fails closed: with this variable set the child would neither start the
    /// app's keyboard features nor write a real keyboard.
    private func pluma(_ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = try XCTUnwrap(Bundle.main.executableURL)
        process.arguments = arguments
        process.environment = ["XCTestConfigurationFilePath": "caps-guardian-test"]
        return process
    }

    func testGuardianRemovesOnlyOurEntryAfterSIGKILL() throws {
        let url = try storeFile()
        let store = FileKeyboardStore(url: url)
        let host = try pluma([
            CapsLockCommandLine.guardianHostFlag, CapsLockCommandLine.storeFileFlag, url.path
        ])
        let output = Pipe()
        host.standardOutput = output
        try host.run()
        defer { if host.isRunning { kill(host.processIdentifier, SIGKILL) } }

        let said = String(data: output.fileHandleForReading.availableData, encoding: .utf8)
        XCTAssertEqual(said, "armed\n")
        XCTAssertEqual(
            describe(store.keyboards().last?.table),
            describe(RealTables.common + RealTables.caps)
        )

        // Another app changes a map while Pluma is running.
        let thirdParty = RealTables.table([(0x7_0000_0064, 0x7_0000_0035)])
        XCTAssertTrue(store.setTable(thirdParty + RealTables.caps, on: secondID))

        kill(host.processIdentifier, SIGKILL)
        host.waitUntilExit()
        XCTAssertEqual(host.terminationReason, .uncaughtSignal)

        let wanted = [describe(RealTables.builtIn), describe(thirdParty)]
        let deadline = Date().addingTimeInterval(10)
        while store.keyboards().map({ describe($0.table) }) != wanted, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(store.keyboards().map { describe($0.table) }, wanted)
    }

    func testAnUnknownArgumentExitsWithoutWriting() throws {
        let url = try storeFile()
        let before = try Data(contentsOf: url)
        let process = try pluma([
            CapsLockCommandLine.clearFlag, CapsLockCommandLine.storeFileFlag, url.path, "--extra"
        ])
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 2)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }
}

/// Every caller in the app, through the expander.
@MainActor
final class CapsLockLifecycleTests: XCTestCase {
    private final class Switches {
        var hyperkeyRunning = false
        var screenLocked = false
        var tapFails = false
        var capsTurnedOff = 0
    }

    private var fake: FakeKeyboardStore!
    private var remap: CapsLockHIDRemap!
    private var guardian: CapsLockGuardian!
    private var defaults: UserDefaults!
    private var expander: CapsLockExpander!
    private let switches = Switches()
    private let suite = "CapsLockLifecycleTests"

    private func install(timeout: TimeInterval = 2) {
        fake = FakeKeyboardStore(builtIn: RealTables.builtIn, second: RealTables.common)
        remap = CapsLockHIDRemap(store: fake, timeout: timeout)
        guardian = CapsLockGuardian(command: ["/usr/bin/true"])
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        Preferences.setCapsShortcutsEnabled(true, to: defaults)
        let switches = switches
        expander = CapsLockExpander(
            defaults: defaults,
            remap: remap,
            guardian: guardian,
            startTap: { if switches.tapFails { throw CapsLockExpanderError.tapCreateFailed } },
            isHyperkeyRunning: { switches.hyperkeyRunning },
            isScreenLocked: { switches.screenLocked },
            turnOffCapsLock: { switches.capsTurnedOff += 1 }
        )
    }

    override func tearDown() async throws {
        guardian?.disarm()
        defaults?.removePersistentDomain(forName: suite)
    }

    /// One poll, including the background read it starts.
    private func tick() async {
        expander.reevaluate()
        await expander.presenceProbe?.value
    }

    private func assertApplied(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(
            describe(fake.table(builtInID)), describe(RealTables.builtIn + RealTables.caps),
            file: file, line: line
        )
        XCTAssertEqual(
            describe(fake.table(secondID)), describe(RealTables.common + RealTables.caps),
            file: file, line: line
        )
        XCTAssertTrue(guardian.isArmed, "guardian armed", file: file, line: line)
    }

    private func assertRestored(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(describe(fake.table(builtInID)), describe(RealTables.builtIn), file: file, line: line)
        XCTAssertEqual(describe(fake.table(secondID)), describe(RealTables.common), file: file, line: line)
        XCTAssertFalse(guardian.isArmed, "guardian disarmed", file: file, line: line)
    }

    func testEnablingThenQuitting() async {
        install()
        await tick()
        assertApplied()
        XCTAssertEqual(expander.status, .active)
        await tick()
        XCTAssertEqual(fake.writeCount, 2, "a steady poll writes nothing")
        expander.stopMonitoring()
        assertRestored()
        XCTAssertEqual(switches.capsTurnedOff, 1)
    }

    func testRestoreCapsLock() async {
        install()
        await tick()
        expander.restoreCapsLock()
        assertRestored()
        XCTAssertEqual(expander.status, .off)
    }

    func testScreenLockThenUnlock() async {
        install()
        await tick()
        expander.handleScreenLock()
        assertRestored()
        expander.handleWake()
        await expander.presenceProbe?.value
        assertApplied()
    }

    /// The poll and a display wake both run while the screen is still locked.
    /// Neither may take Caps Lock away from the password field.
    func testNothingReappliesTheEntryWhileTheScreenIsLocked() async {
        install()
        await tick()
        switches.screenLocked = true
        expander.handleScreenLock()
        await tick()
        expander.handleWake()
        await tick()
        assertRestored()
        XCTAssertEqual(switches.capsTurnedOff, 1, "Caps Lock is left alone while typing a password")
        switches.screenLocked = false
        expander.handleWake()
        await expander.presenceProbe?.value
        assertApplied()
    }

    func testHyperkeyPause() async {
        install()
        await tick()
        switches.hyperkeyRunning = true
        await tick()
        assertRestored()
        XCTAssertEqual(expander.status, .pausedHyperkeyRunning)
    }

    func testTurningTheFeatureOff() async {
        install()
        await tick()
        Preferences.setCapsShortcutsEnabled(false, to: defaults)
        await tick()
        assertRestored()
    }

    func testThePollRemovesALeftoverEntryWhileTheFeatureIsOff() async {
        install()
        Preferences.setCapsShortcutsEnabled(false, to: defaults)
        fake.put(RealTables.builtIn + RealTables.caps, on: builtInID)
        await tick()
        await tick()
        assertRestored()
        XCTAssertEqual(switches.capsTurnedOff, 1)
        await tick()
        XCTAssertEqual(fake.writeCount, 1)
    }

    func testATapThatCannotStartLeavesNoEntry() async {
        install()
        await tick()
        switches.tapFails = true
        await tick()
        assertRestored()
        XCTAssertEqual(expander.status, .needsPermission)
    }

    func testAKeyboardAttachedMidSessionGetsTheEntryWithinTwoPolls() async {
        install()
        await tick()
        fake.put(RealTables.common, on: 7)
        await tick()
        await tick()
        XCTAssertEqual(describe(fake.table(7)), describe(RealTables.common + RealTables.caps))
        XCTAssertEqual(fake.writeCount, 3)
        assertApplied()
    }

    func testARefusingKeyboardDoesNotCauseAWriteOnEveryPoll() async {
        install()
        fake.always(.ignore, on: secondID)
        for _ in 0..<10 { await tick() }
        XCTAssertEqual(fake.writes(secondID), 3)
        XCTAssertEqual(expander.status, .active)
        XCTAssertEqual(expander.lastError?.contains("Second"), true)
    }

    func testUnlockAndWakeTryARefusingKeyboardAgain() async {
        install()
        fake.always(.ignore, on: secondID)
        for _ in 0..<5 { await tick() }
        XCTAssertEqual(fake.writes(secondID), 3)
        fake.always(.accept, on: secondID)
        expander.handleWake()
        await expander.presenceProbe?.value
        assertApplied()
    }

    func testEveryKeyboardRefusingStopsWritingAndReportsIt() async {
        install()
        fake.always(.reject, on: builtInID)
        fake.always(.reject, on: secondID)
        for _ in 0..<10 { await tick() }
        XCTAssertEqual(fake.writeCount, 6)
        XCTAssertEqual(expander.status, .needsPermission)
        XCTAssertFalse(guardian.isArmed)
    }

    func testARefusedClearKeepsTheGuardianArmedAndStopsWriting() async {
        install()
        await tick()
        fake.always(.ignore, on: secondID)
        Preferences.setCapsShortcutsEnabled(false, to: defaults)
        for _ in 0..<10 { await tick() }
        XCTAssertEqual(fake.writes(secondID), 4, "one apply and three refused clears")
        XCTAssertTrue(guardian.isArmed)
        XCTAssertEqual(switches.capsTurnedOff, 1, "Caps is not switched off on every poll")
    }

    func testAStuckFirstWriteLeavesTheGuardianArmed() async {
        install(timeout: 0.2)
        let gate = DispatchSemaphore(value: 0)
        fake.writeGate = gate
        expander.reevaluate()
        XCTAssertTrue(guardian.isArmed)
        gate.signal()
        await expander.presenceProbe?.value
    }
}
