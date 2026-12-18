import Carbon.HIToolbox
import XCTest
@testable import Pluma

final class CapsLockExpanderTests: XCTestCase {
    private let t0: TimeInterval = 1_000

    func testOrdinaryTypingPassesThroughUnmodified() {
        var machine = CapsLockStateMachine()
        XCTAssertEqual(machine.handle(.otherKeyDown, at: t0), .passUnmodified)
        XCTAssertEqual(machine.handle(.otherKeyUp, at: t0 + 0.01), .passUnmodified)
        XCTAssertFalse(machine.capsHeld)
    }

    func testCapsDownIsConsumedAndArms() {
        var machine = CapsLockStateMachine()
        XCTAssertEqual(machine.handle(.capsDown, at: t0), .consume)
        XCTAssertTrue(machine.capsHeld)
    }

    func testKeyWhileHeldPassesWithCapsChord() {
        var machine = CapsLockStateMachine()
        _ = machine.handle(.capsDown, at: t0)
        XCTAssertEqual(machine.handle(.otherKeyDown, at: t0 + 0.05), .passWithCapsChord)
        XCTAssertEqual(machine.handle(.otherKeyUp, at: t0 + 0.06), .passWithCapsChord)
    }

    // Pluma's own synthetic ⌘C/⌘V must pass the tap untouched while Caps is
    // held — and must not advance the machine, so the hold survives them.
    func testSyntheticEventPassesUntouchedWhileCapsHeld() {
        let state = CapsTapState()
        XCTAssertEqual(state.verdict(type: .keyDown, keyCode: Int64(kVK_F18)), .consume)
        XCTAssertTrue(state.isCapsHeld())
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_C), isSynthetic: true),
            .passUnmodified
        )
        XCTAssertEqual(
            state.verdict(type: .keyUp, keyCode: Int64(kVK_ANSI_C), isSynthetic: true),
            .passUnmodified
        )
        XCTAssertTrue(state.isCapsHeld())
        // A real key while held still gets the chord.
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_L)),
            .passWithCapsChord
        )
    }

    func testSyntheticMarkerRoundTrip() {
        guard
            let marked = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true),
            let unmarked = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true)
        else { return XCTFail("could not create CGEvents") }
        SyntheticEventMarker.mark(marked)
        XCTAssertTrue(SyntheticEventMarker.isPlumaEvent(marked))
        XCTAssertFalse(SyntheticEventMarker.isPlumaEvent(unmarked))
    }

    func testIsCapsHeldClearsOnRelease() {
        let state = CapsTapState()
        _ = state.verdict(type: .keyDown, keyCode: Int64(kVK_F18))
        _ = state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_L))
        XCTAssertTrue(state.isCapsHeld())
        _ = state.verdict(type: .keyUp, keyCode: Int64(kVK_F18))
        XCTAssertFalse(state.isCapsHeld())
    }

    // A chord fires once per physical press: OS autorepeat of the chorded key
    // must be swallowed, not re-sent with the Caps chord (a held ⇪2 kept
    // reopening the screenshot tool).
    func testAutorepeatWhileHeldIsConsumedNotRefired() {
        var machine = CapsLockStateMachine()
        _ = machine.handle(.capsDown, at: t0)
        XCTAssertEqual(machine.handle(.otherKeyDown, at: t0 + 0.05), .passWithCapsChord)
        XCTAssertEqual(machine.handle(.otherKeyRepeat, at: t0 + 0.4), .consume)
        XCTAssertEqual(machine.handle(.otherKeyRepeat, at: t0 + 0.5), .consume)
        XCTAssertEqual(machine.handle(.otherKeyUp, at: t0 + 0.6), .passWithCapsChord)
        // The repeat marked the hold as used, so release must not toggle Caps Lock.
        XCTAssertEqual(machine.handle(.capsUp, at: t0 + 0.7), .consume)
    }

    func testAutorepeatWithoutCapsPassesUnmodified() {
        var machine = CapsLockStateMachine()
        XCTAssertEqual(machine.handle(.otherKeyDown, at: t0), .passUnmodified)
        XCTAssertEqual(machine.handle(.otherKeyRepeat, at: t0 + 0.4), .passUnmodified)
    }

    func testDistinctPressesEachFireTheChord() {
        var machine = CapsLockStateMachine()
        _ = machine.handle(.capsDown, at: t0)
        for i in 0..<4 {
            let at = t0 + 0.1 + Double(i) * 0.2
            XCTAssertEqual(machine.handle(.otherKeyDown, at: at), .passWithCapsChord)
            XCTAssertEqual(machine.handle(.otherKeyUp, at: at + 0.05), .passWithCapsChord)
        }
    }

    func testVerdictRoutesAutorepeatKeyDowns() {
        let state = CapsTapState()
        _ = state.verdict(type: .keyDown, keyCode: Int64(kVK_F18))
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2)),
            .passWithCapsChord
        )
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2), isAutorepeat: true),
            .consume
        )
    }

    // Mashing the same chord must deliver exactly one chorded press: there is
    // no way to know whether the receiving app acted on the shortcut, so the
    // tap suppresses identical re-presses inside a sliding window instead.
    func testMashedChordFiresOnce() {
        let state = CapsTapState()
        _ = state.verdict(type: .keyDown, keyCode: Int64(kVK_F18), at: t0)
        var fired = 0
        for i in 0..<6 {
            let at = t0 + 0.1 + Double(i) * 0.15
            let down = state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2), at: at)
            let up = state.verdict(type: .keyUp, keyCode: Int64(kVK_ANSI_2), at: at + 0.05)
            if down == .passWithCapsChord {
                fired += 1
                XCTAssertEqual(up, .passWithCapsChord)
            } else {
                XCTAssertEqual(down, .consume)
                // A suppressed press must not leak a bare keyUp either.
                XCTAssertEqual(up, .consume)
            }
        }
        XCTAssertEqual(fired, 1)
    }

    func testRepressAfterPauseFiresAgain() {
        let state = CapsTapState()
        _ = state.verdict(type: .keyDown, keyCode: Int64(kVK_F18), at: t0)
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2), at: t0 + 0.1),
            .passWithCapsChord
        )
        _ = state.verdict(type: .keyUp, keyCode: Int64(kVK_ANSI_2), at: t0 + 0.15)
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2), at: t0 + 0.8),
            .passWithCapsChord
        )
    }

    // Every suppressed press slides the window, so continuous mashing never
    // sneaks a second fire through.
    func testSlidingWindowKeepsSuppressingWhileMashing() {
        let state = CapsTapState()
        _ = state.verdict(type: .keyDown, keyCode: Int64(kVK_F18), at: t0)
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2), at: t0 + 0.1),
            .passWithCapsChord
        )
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2), at: t0 + 0.5),
            .consume
        )
        // 0.8s after the FIRST press, but 0.4s after the last suppressed one.
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2), at: t0 + 0.9),
            .consume
        )
    }

    func testDifferentChordKeysAreNotDebounced() {
        let state = CapsTapState()
        _ = state.verdict(type: .keyDown, keyCode: Int64(kVK_F18), at: t0)
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_2), at: t0 + 0.1),
            .passWithCapsChord
        )
        XCTAssertEqual(
            state.verdict(type: .keyDown, keyCode: Int64(kVK_ANSI_L), at: t0 + 0.2),
            .passWithCapsChord
        )
    }

    func testReleaseAfterChordIsConsumedSilently() {
        var machine = CapsLockStateMachine()
        _ = machine.handle(.capsDown, at: t0)
        _ = machine.handle(.otherKeyDown, at: t0 + 0.05)
        XCTAssertEqual(machine.handle(.capsUp, at: t0 + 0.1), .consume)
        XCTAssertFalse(machine.capsHeld)
    }

    func testQuickTapTogglesCapsLock() {
        var machine = CapsLockStateMachine()
        _ = machine.handle(.capsDown, at: t0)
        XCTAssertEqual(
            machine.handle(.capsUp, at: t0 + 0.1),
            .consumeAndToggleCapsLock
        )
        XCTAssertFalse(machine.capsHeld)
    }

    func testSlowHoldWithoutChordDoesNotToggle() {
        var machine = CapsLockStateMachine()
        _ = machine.handle(.capsDown, at: t0)
        XCTAssertEqual(
            machine.handle(.capsUp, at: t0 + 0.5),
            .consume
        )
    }

    func testTapToggleCanBeDisabled() {
        var machine = CapsLockStateMachine()
        machine.tapTogglesCapsLock = false
        _ = machine.handle(.capsDown, at: t0)
        XCTAssertEqual(machine.handle(.capsUp, at: t0 + 0.1), .consume)
    }

    func testKeyUpBeforeCapsDoesNotSuppressTap() {
        // Hold A, press Caps, release A, release Caps quickly → still a tap.
        var machine = CapsLockStateMachine()
        _ = machine.handle(.otherKeyDown, at: t0)
        _ = machine.handle(.capsDown, at: t0 + 0.05)
        XCTAssertEqual(machine.handle(.otherKeyUp, at: t0 + 0.06), .passWithCapsChord)
        XCTAssertEqual(
            machine.handle(.capsUp, at: t0 + 0.1),
            .consumeAndToggleCapsLock
        )
    }

    func testForceReleaseClearsStrandedHold() {
        var machine = CapsLockStateMachine()
        _ = machine.handle(.capsDown, at: t0)
        XCTAssertEqual(machine.handle(.forceRelease, at: t0 + 0.05), .passUnmodified)
        XCTAssertFalse(machine.capsHeld)
        XCTAssertEqual(machine.handle(.otherKeyDown, at: t0 + 0.1), .passUnmodified)
    }

    func testMaxHoldCeilingAbandonsStrandedModifier() {
        var machine = CapsLockStateMachine()
        machine.maxHold = 0.2
        _ = machine.handle(.capsDown, at: t0)
        // No capsUp — next key after ceiling must pass unmodified.
        XCTAssertEqual(machine.handle(.otherKeyDown, at: t0 + 0.5), .passUnmodified)
        XCTAssertFalse(machine.capsHeld)
    }

    func testTypingResumesAfterRelease() {
        var machine = CapsLockStateMachine()
        _ = machine.handle(.capsDown, at: t0)
        _ = machine.handle(.otherKeyDown, at: t0 + 0.05)
        _ = machine.handle(.capsUp, at: t0 + 0.1)
        XCTAssertEqual(machine.handle(.otherKeyDown, at: t0 + 0.2), .passUnmodified)
    }

    func testAligningCapsChordFlipsShift() {
        let three = GlobalShortcut.default
        XCTAssertTrue(three.isCapsChord)
        let four = three.aligningCapsChord(includesShift: true)
        XCTAssertTrue(four.isCapsChord)
        XCTAssertNotEqual(three.carbonModifiers, four.carbonModifiers)
        let back = four.aligningCapsChord(includesShift: false)
        XCTAssertEqual(back.carbonModifiers, three.carbonModifiers)
    }

    func testNonCapsShortcutIsUnchangedByAlign() {
        let custom = GlobalShortcut(
            keyCode: 0,
            carbonModifiers: UInt32(cmdKey | shiftKey),
            display: "⇧⌘A"
        )
        let aligned = custom.aligningCapsChord(includesShift: true)
        XCTAssertEqual(aligned, custom)
    }

    // MARK: - hidutil dump parsing

    /// Real `hidutil property --get UserKeyMapping` output on macOS 26. Note the
    /// key order: Dst comes first. Reading the pair positionally made every poll
    /// think the mapping was missing and re-apply it every few seconds.
    func testKeyboardRemapsExcludeOtherHIDServices() throws {
        let args = CapsLockHIDRemap.propertyArguments
        XCTAssertEqual(Array(args.prefix(2)), ["property", "--matching"])
        let json = try XCTUnwrap(args.last?.data(using: .utf8))
        XCTAssertEqual(try JSONDecoder().decode([String: Int].self, from: json),
                       ["PrimaryUsagePage": 1, "PrimaryUsage": 6])
    }

    func testParsesDumpWithDstBeforeSrc() {
        let dump = """
        (
                {
                HIDKeyboardModifierMappingDst = 30064771181;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        """
        let entries = CapsLockHIDRemap.entries(fromDump: dump)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.HIDKeyboardModifierMappingSrc, CapsLockHIDRemap.capsLockUsage)
        XCTAssertEqual(entries.first?.HIDKeyboardModifierMappingDst, CapsLockHIDRemap.f18Usage)
    }

    /// A second remap must survive: `apply` derives the crash-restore snapshot
    /// from this parse, so a dropped entry would silently wipe the user's remap.
    func testParsesMultipleEntriesWithoutCrossPairing() {
        let dump = """
        (
                {
                HIDKeyboardModifierMappingDst = 30064771113;
                HIDKeyboardModifierMappingSrc = 30064771110;
            },
                {
                HIDKeyboardModifierMappingDst = 30064771181;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        """
        let entries = CapsLockHIDRemap.entries(fromDump: dump)
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries.contains(
            .init(
                HIDKeyboardModifierMappingSrc: CapsLockHIDRemap.capsLockUsage,
                HIDKeyboardModifierMappingDst: CapsLockHIDRemap.f18Usage
            )
        ))
        XCTAssertTrue(entries.contains(
            .init(HIDKeyboardModifierMappingSrc: 30_064_771_110, HIDKeyboardModifierMappingDst: 30_064_771_113)
        ))
    }

    func testParsesHexAndJSONForms() {
        let hexDump = """
        (
                {
                HIDKeyboardModifierMappingSrc = 0x700000039;
                HIDKeyboardModifierMappingDst = 0x70000006D;
            }
        )
        """
        XCTAssertEqual(
            CapsLockHIDRemap.entries(fromDump: hexDump).first?.HIDKeyboardModifierMappingSrc,
            CapsLockHIDRemap.capsLockUsage
        )

        let json = """
        [{"HIDKeyboardModifierMappingSrc":30064771129,"HIDKeyboardModifierMappingDst":30064771181}]
        """
        XCTAssertEqual(
            CapsLockHIDRemap.entries(fromDump: json).first?.HIDKeyboardModifierMappingDst,
            CapsLockHIDRemap.f18Usage
        )
    }

    func testEmptyDumpFormsParseAsNoEntries() {
        for text in ["", "()", "null", "(null)", "(\n)"] {
            XCTAssertTrue(
                CapsLockHIDRemap.entries(fromDump: text).isEmpty,
                "expected no entries for \(text.debugDescription)"
            )
        }
    }

    // MARK: - Per-device tables and bloat

    private func block(src: UInt64, dst: UInt64) -> String {
        """
                {
                HIDKeyboardModifierMappingDst = \(dst);
                HIDKeyboardModifierMappingSrc = \(src);
            },

        """
    }

    /// `hidutil --get` prints one table per HID service. The same list repeated
    /// per device must collapse to one copy of each mapping — concatenating it
    /// and writing it back is what multiplied the table by ~145 per write.
    func testPerDeviceTablesCollapseToDistinctEntries() {
        let table = CapsLockHIDRemap.table(fromDump: perDeviceDump(devices: 3))
        XCTAssertEqual(table.entries.count, 2)
        XCTAssertEqual(table.rawCount, 6)
        XCTAssertEqual(table.entries.first?.HIDKeyboardModifierMappingSrc, 30_064_771_110,
                       "first-seen order is kept")
    }

    /// Every device holding the same list is the normal, healthy layout (the
    /// repaired table on a 145-device Mac is exactly this). Flagging it would
    /// make launch recovery rewrite a healthy table every time.
    func testIdenticalPerDeviceTablesAreNotBloated() {
        XCTAssertFalse(CapsLockHIDRemap.table(fromDump: perDeviceDump(devices: 3)).isBloated)
        XCTAssertFalse(CapsLockHIDRemap.table(fromDump: perDeviceDump(devices: 145)).isBloated)
    }

    /// Bloat is a mapping repeated *within one device's* table.
    func testDuplicatesWithinOneDeviceAreBloated() {
        var dump = "RegistryID  Key                   Value\n100000a23   UserKeyMapping   (\n"
        dump += block(src: 1, dst: 2) + block(src: 1, dst: 2) + ")\n"
        let table = CapsLockHIDRemap.table(fromDump: dump)
        XCTAssertEqual(table.entries.count, 1)
        XCTAssertTrue(table.isBloated)
    }

    private func perDeviceDump(devices: Int) -> String {
        var dump = "RegistryID  Key                   Value\n"
        for device in 0..<devices {
            dump += "10000\(device)a23   UserKeyMapping   (\n"
            dump += block(src: 30_064_771_110, dst: 30_064_771_113)
            dump += block(src: CapsLockHIDRemap.capsLockUsage, dst: CapsLockHIDRemap.f18Usage)
            dump += ")\n"
        }
        return dump
    }

    func testCleanTableIsNotBloated() {
        let dump = "(\n" + block(src: 1, dst: 2) + block(src: 3, dst: 4) + ")"
        let table = CapsLockHIDRemap.table(fromDump: dump)
        XCTAssertEqual(table.entries.count, 2)
        XCTAssertFalse(table.isBloated)
    }

    /// A Src with no Dst must never borrow the next block's Dst.
    func testIncompleteBlockDoesNotPairAcrossBlocks() {
        let dump = """
        (
                {
                HIDKeyboardModifierMappingSrc = 1;
            },
                {
                HIDKeyboardModifierMappingDst = 2;
            }
        )
        """
        XCTAssertTrue(CapsLockHIDRemap.entries(fromDump: dump).isEmpty)
    }

    func testKeyMatchingRequiresTheFullKeyAndHandlesTruncatedInput() {
        let valid = block(src: 1, dst: 2)
        let nearMatch = valid.replacingOccurrences(of: "MappingSrc", with: "MappingSrX")
        let dump = valid + nearMatch + "UserKeyMappin"
        let table = CapsLockHIDRemap.table(fromDump: dump)
        XCTAssertEqual(table.entries, [.init(HIDKeyboardModifierMappingSrc: 1, HIDKeyboardModifierMappingDst: 2)])
        XCTAssertEqual(table.rawCount, 1)
        XCTAssertFalse(table.isBloated)
    }

    /// The table this Mac actually reached: ~145 devices × ~1,740 duplicated
    /// entries (31 MB). The old parser took ~2 s and 1–3 GB per call on it, on
    /// the main thread, several times per poll. It must now be a single linear
    /// pass whose result is bounded by the number of *distinct* mappings.
    func testHugeBloatedDumpParsesQuicklyIntoFewEntries() {
        var oneDevice = "100000a23   UserKeyMapping   (\n"
        for copy in 0..<145 {
            for distinct in 0..<12 {
                oneDevice += block(src: 0xc000000e2 + UInt64(distinct), dst: 0x700000068 + UInt64(distinct))
                _ = copy
            }
        }
        oneDevice += ")\n"
        let dump = String(repeating: oneDevice, count: 145)
        XCTAssertGreaterThan(dump.utf8.count, 25_000_000, "fixture should be of the size seen in the wild")

        let start = Date()
        let table = CapsLockHIDRemap.table(fromDump: dump)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(table.entries.count, 12)
        XCTAssertEqual(table.rawCount, 145 * 145 * 12)
        XCTAssertTrue(table.isBloated)
        XCTAssertLessThan(elapsed, 5, "a 31 MB dump should parse in well under a second, not seconds")
    }
}
