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
}
