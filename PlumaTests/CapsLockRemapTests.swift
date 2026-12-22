import XCTest
@testable import Pluma

/// Key maps as macOS holds them: one ordered list per keyboard.
typealias KeyTable = [[String: UInt64]]

/// Real tables from 2026-12-18, the day a second keyboard was plugged in.
enum RealTables {
    static func table(_ pairs: [(UInt64, UInt64)]) -> KeyTable {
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
func describe(_ table: KeyTable?) -> [String] {
    (table ?? []).map {
        String(
            format: "%llX>%llX",
            $0["HIDKeyboardModifierMappingSrc"] ?? 0,
            $0["HIDKeyboardModifierMappingDst"] ?? 0
        )
    }
}

/// Stands in for `hidutil`: `--get` prints one table per keyboard, `--set`
/// writes one list to every keyboard matched.
private final class FakeHidutil {
    var builtIn: KeyTable
    var second: KeyTable

    init(builtIn: KeyTable, second: KeyTable) {
        self.builtIn = builtIn
        self.second = second
    }

    func run(_ arguments: [String]) throws -> String {
        if arguments.contains("--set") {
            let data = Data((arguments.last ?? "").utf8)
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let entries = (object?["UserKeyMapping"] as? [[String: NSNumber]] ?? [])
                .map { $0.mapValues(\.uint64Value) }
            set(entries)
            return ""
        }
        var dump = "RegistryID  Key                   Value\n"
        for (id, table) in [("1000a8ccc", builtIn), ("1002949db", second)] {
            dump += "\(id)   UserKeyMapping   (\n"
            for entry in table {
                dump += "{ HIDKeyboardModifierMappingDst = \(entry["HIDKeyboardModifierMappingDst"] ?? 0);"
                dump += " HIDKeyboardModifierMappingSrc = \(entry["HIDKeyboardModifierMappingSrc"] ?? 0); },\n"
            }
            dump += ")\n"
        }
        return dump
    }

    func set(_ entries: KeyTable) {
        builtIn = entries
        second = entries
    }
}

/// Pluma may add and remove only its own Caps -> F18 entry, keyboard by keyboard.
final class CapsLockRemapTests: XCTestCase {
    private var fake: FakeHidutil!

    override func tearDown() {
        CapsLockHIDRemap.hidutilOverride = nil
        super.tearDown()
    }

    private func install(builtIn: KeyTable, second: KeyTable) {
        let fake = FakeHidutil(builtIn: builtIn, second: second)
        self.fake = fake
        CapsLockHIDRemap.hidutilOverride = { try fake.run($0) }
    }

    private func assertTables(
        builtIn: KeyTable, second: KeyTable,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(describe(fake.builtIn), describe(builtIn), "built-in", file: file, line: line)
        XCTAssertEqual(describe(fake.second), describe(second), "second", file: file, line: line)
    }

    func testApplyLeavesEveryOtherEntryOnItsOwnKeyboard() throws {
        install(builtIn: RealTables.builtIn, second: RealTables.common)
        try CapsLockHIDRemap.apply()
        assertTables(
            builtIn: RealTables.builtIn + RealTables.caps,
            second: RealTables.common + RealTables.caps
        )
    }

    func testClearLeavesEveryOtherEntryOnItsOwnKeyboard() throws {
        install(
            builtIn: RealTables.builtIn + RealTables.caps,
            second: RealTables.common + RealTables.caps
        )
        try CapsLockHIDRemap.clearOurMapping()
        assertTables(builtIn: RealTables.builtIn, second: RealTables.common)
    }

    func testLaunchRecoveryLeavesEveryOtherEntryOnItsOwnKeyboard() {
        install(
            builtIn: RealTables.builtIn + RealTables.caps,
            second: RealTables.common + RealTables.caps
        )
        XCTAssertTrue(CapsLockHIDRemap.recoverAtLaunch())
        assertTables(builtIn: RealTables.builtIn, second: RealTables.common)
    }

    func testCrashAfterThirdPartyChangeRemovesOnlyOurEntry() throws {
        install(builtIn: RealTables.builtIn, second: RealTables.common)
        let restoreJSON = try CapsLockHIDRemap.apply()
        let thirdParty = RealTables.table([(0x7_0000_0064, 0x7_0000_0035)])
        fake.second = thirdParty + RealTables.caps
        // What the armed guardian runs at EOF.
        _ = try fake.run(["--set", "{\"UserKeyMapping\":\(restoreJSON)}"])
        assertTables(builtIn: RealTables.builtIn, second: thirdParty)
    }
}
