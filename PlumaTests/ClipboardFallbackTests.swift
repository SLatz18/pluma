import AppKit
import Foundation
import XCTest
@testable import Pluma

/// #48. Covers the parts of the clipboard fallback that do not need a live model
/// or a real global hotkey: preference round-tripping, shortcut conflict
/// detection, and PasteboardAccess's privacy-aware read path.
final class ClipboardFallbackTests: XCTestCase {
    // MARK: - Preferences

    func testClipboardFallbackIsOffByDefault() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // It reads the general pasteboard, which can prompt, so it must never
        // enable itself.
        XCTAssertFalse(Preferences.clipboardFallbackEnabled(from: defaults))
    }

    func testClipboardFallbackTogglePersists() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        Preferences.setClipboardFallbackEnabled(true, to: defaults)
        XCTAssertTrue(Preferences.clipboardFallbackEnabled(from: defaults))

        Preferences.setClipboardFallbackEnabled(false, to: defaults)
        XCTAssertFalse(Preferences.clipboardFallbackEnabled(from: defaults))
    }

    func testClipboardShortcutDefaultsToCapsLockR() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(Preferences.clipboardShortcut(from: defaults), .clipboardDefault)
        XCTAssertEqual(Preferences.clipboardShortcut(from: defaults).display, "⇪R")
    }

    func testClipboardShortcutRoundTrips() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let custom = GlobalShortcut(keyCode: 40, carbonModifiers: 4096, display: "⌃K")

        Preferences.saveClipboardShortcut(custom, to: defaults)

        XCTAssertEqual(Preferences.clipboardShortcut(from: defaults), custom)
    }

    func testClipboardShortcutIsIndependentOfTheOtherTwo() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let custom = GlobalShortcut(keyCode: 40, carbonModifiers: 4096, display: "⌃K")

        Preferences.saveClipboardShortcut(custom, to: defaults)

        // Carbon keys them separately; a shared key would silently rebind another
        // feature's chord.
        XCTAssertEqual(Preferences.globalShortcut(from: defaults), .default)
        XCTAssertEqual(Preferences.dictationShortcut(from: defaults), .dictationDefault)
    }

    // MARK: - Conflict detection

    func testConflictIsReportedAgainstTheSelectionShortcut() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let conflict = ClipboardRewriteController.conflict(for: .default, defaults: defaults)

        XCTAssertNotNil(conflict)
        XCTAssertTrue(conflict?.contains("Rewrite Selection") == true)
    }

    func testConflictIsReportedAgainstTheDictationShortcut() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let conflict = ClipboardRewriteController.conflict(
            for: .dictationDefault,
            defaults: defaults
        )

        XCTAssertNotNil(conflict)
        XCTAssertTrue(conflict?.contains("Dictation") == true)
    }

    func testTheDefaultClipboardChordDoesNotConflict() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // ⇪R has to be free out of the box, or the feature is dead on arrival.
        XCTAssertNil(
            ClipboardRewriteController.conflict(for: .clipboardDefault, defaults: defaults)
        )
    }

    func testConflictIsReportedAgainstTheReaderShortcut() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let conflict = ClipboardRewriteController.conflict(
            for: .readerDefault,
            defaults: defaults
        )

        XCTAssertNotNil(conflict)
        XCTAssertTrue(conflict?.contains("Reader") == true)
    }

    func testConflictIsReportedAgainstTheDraftReplyShortcut() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let conflict = ClipboardRewriteController.conflict(
            for: .draftReplyDefault,
            defaults: defaults
        )

        XCTAssertNotNil(conflict)
        XCTAssertTrue(conflict?.contains("Draft a Reply") == true)
    }

    @MainActor
    func testCancelledRewriteLeavesClipboardAlone() async {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let controller = ClipboardRewriteController(defaults: defaults)
        let board = makePasteboard(containing: "Original")
        defer { board.releaseGlobally() }
        let started = board.changeCount
        let write = Task { @MainActor in
            _ = controller.commitRewrite("Cancelled", replacing: "Original", expectedChangeCount: started, on: board)
        }
        write.cancel()
        await write.value
        XCTAssertEqual(board.changeCount, started)
        XCTAssertEqual(board.string(forType: .string), "Original")
    }

    @MainActor
    func testDismissReleasesUndoPayload() {
        final class Payload {}
        let feedback = RewriteFeedbackController()
        weak var retained: Payload?
        do {
            let payload = Payload()
            retained = payload
            feedback.showResult(
                original: "Original", revised: "Revised", pipeline: "Improve",
                destination: "Ready to paste", pasteHint: true,
                onUndo: { [payload] in
                    _ = payload
                    return .restored
                },
                showPanel: { _ in }
            )
        }
        XCTAssertNotNil(retained)
        feedback.dismiss()
        XCTAssertNil(retained)
    }

    @MainActor
    func testLateRewriteNeverOverwritesANewerCopy() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let controller = ClipboardRewriteController(defaults: defaults)
        let board = makePasteboard(containing: "Original")
        defer { board.releaseGlobally() }
        let started = board.changeCount
        PasteboardAccess.writeString("New copy", to: board)
        guard case .changed = controller.commitRewrite(
            "Late edit", replacing: "Original", expectedChangeCount: started, on: board
        ) else { return XCTFail("A newer copy should cancel the rewrite") }
        XCTAssertEqual(board.string(forType: .string), "New copy")
    }

    @MainActor
    func testFreshCopyOfSameWordsIsEligibleAndCannotBeUndoneByPreviousRun() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let controller = ClipboardRewriteController(defaults: defaults)
        let board = makePasteboard(containing: "Original")
        defer { board.releaseGlobally() }
        guard case .written(let change) = controller.commitRewrite(
            "Revised", replacing: "Original", expectedChangeCount: board.changeCount, on: board
        ) else { return XCTFail("Expected a successful rewrite") }
        XCTAssertTrue(controller.isLastWrite(on: board))
        PasteboardAccess.writeString("Revised", to: board)
        XCTAssertFalse(controller.isLastWrite(on: board))
        XCTAssertEqual(controller.undo(change, on: board), .contentChanged)
        XCTAssertEqual(board.string(forType: .string), "Revised")
    }

    @MainActor
    func testUndoRestoresAllClipboardRepresentations() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let controller = ClipboardRewriteController(defaults: defaults)
        let board = makePasteboard()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        let rich = Data("{\\rtf1 Original}".utf8)
        XCTAssertTrue(item.setString("Original", forType: .string))
        XCTAssertTrue(item.setData(rich, forType: .rtf))
        XCTAssertTrue(board.writeObjects([item]))
        guard case .written(let change) = controller.commitRewrite(
            "Revised", replacing: "Original", expectedChangeCount: board.changeCount, on: board
        ) else { return XCTFail("Expected a successful rewrite") }
        XCTAssertEqual(board.string(forType: .string), "Revised")
        XCTAssertEqual(controller.undo(change, on: board), .restored)
        XCTAssertEqual(board.string(forType: .string), "Original")
        XCTAssertEqual(board.data(forType: .rtf), rich)
        XCTAssertFalse(controller.isLastWrite(on: board), "Undo should allow another recipe immediately")
        XCTAssertEqual(controller.undo(change, on: board), .contentChanged)
    }

    // MARK: - Safe Undo

    func testClipboardUndoAllowsAnUnchangedPasteboard() {
        XCTAssertTrue(
            ClipboardRewriteController.canSafelyRestoreClipboard(
                expectedChangeCount: 42,
                currentChangeCount: 42
            )
        )
    }

    func testClipboardUndoRefusesToOverwriteNewerCopiedContent() {
        XCTAssertFalse(
            ClipboardRewriteController.canSafelyRestoreClipboard(
                expectedChangeCount: 42,
                currentChangeCount: 43
            )
        )
        XCTAssertFalse(
            ClipboardRewriteController.canSafelyRestoreClipboard(
                expectedChangeCount: nil,
                currentChangeCount: 43
            )
        )
    }

    // MARK: - PasteboardAccess

    func testPreflightIsFalseForAnEmptyPasteboard() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()

        XCTAssertFalse(PasteboardAccess.preflightHasString(on: pasteboard))
    }

    func testPreflightIsTrueWhenPlainTextIsPresent() {
        let pasteboard = makePasteboard(containing: "hello")

        XCTAssertTrue(PasteboardAccess.preflightHasString(on: pasteboard))
    }

    func testReadReturnsTheStringWhenPresent() async throws {
        let pasteboard = makePasteboard(containing: "  Some copied text \n")

        let read = try await PasteboardAccess.readString(from: pasteboard)

        // Read is verbatim; TextEnvelope owns trimming so boundary whitespace
        // can be restored afterwards.
        XCTAssertEqual(read, "  Some copied text \n")
    }

    func testReadThrowsEmptyForWhitespaceOnlyContent() async {
        let pasteboard = makePasteboard(containing: " \n\t ")

        do {
            _ = try await PasteboardAccess.readString(from: pasteboard)
            XCTFail("Expected ReadError.empty")
        } catch let error as PasteboardAccess.ReadError {
            XCTAssertEqual(error, .empty)
        } catch {
            XCTFail("Expected ReadError.empty, got \(error)")
        }
    }

    func testReadThrowsEmptyForAnEmptyPasteboard() async {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()

        do {
            _ = try await PasteboardAccess.readString(from: pasteboard)
            XCTFail("Expected ReadError.empty")
        } catch let error as PasteboardAccess.ReadError {
            XCTAssertEqual(error, .empty)
        } catch {
            XCTFail("Expected ReadError.empty, got \(error)")
        }
    }

    func testWriteReplacesPasteboardContents() {
        let pasteboard = makePasteboard(containing: "before")

        PasteboardAccess.writeString("after", to: pasteboard)

        XCTAssertEqual(pasteboard.string(forType: .string), "after")
    }

    // MARK: - Debouncer

    func testDebouncerSuppressesARepeatedPress() {
        var debouncer = HotkeyDebouncer(interval: 60)

        // Carbon repeats a held chord; without this a long press would queue
        // several rewrites of the same clipboard.
        XCTAssertTrue(debouncer.shouldFire())
        XCTAssertFalse(debouncer.shouldFire())
    }

    func testDebouncerAllowsAPressOnceTheIntervalHasPassed() {
        var debouncer = HotkeyDebouncer(interval: 0)

        XCTAssertTrue(debouncer.shouldFire())
        XCTAssertTrue(debouncer.shouldFire())
    }

    @MainActor
    func testRexDragAndCapsVUseTheAutoCopyWithNoCaretGeometry() throws {
        let board = makePasteboard(containing: "old")
        defer { board.releaseGlobally() }
        let field = AXUIElementCreateSystemWide()
        let tracker = RexDragTracker()
        func send(_ event: CGEvent?) throws {
            let input = try XCTUnwrap(event.flatMap { NSEvent(cgEvent: $0) })
            tracker.handle(input, shortcut: 9, on: board, terminal: { field })
        }
        for (start, end) in [(50.0, 210.0), (210.0, 50.0)] {
            for (type, x) in [(CGEventType.leftMouseDown, start), (.leftMouseDragged, 130), (.leftMouseUp, end)] {
                if type == .leftMouseUp {
                    board.clearContents()
                    board.setString("test of rex pulling ", forType: .string)
                }
                try send(CGEvent(mouseEventSource: nil, mouseType: type,
                                 mouseCursorPosition: CGPoint(x: x, y: 100), mouseButton: .left))
            }
            let v = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
            v.flags = [.maskCommand, .maskControl, .maskAlternate]
            try send(v)
            let version = board.changeCount
            XCTAssertNil(tracker.selectedText(in: AXUIElementCreateApplication(99), on: board, focused: { _ in true }))
            XCTAssertNil(tracker.selectedText(in: field, on: board, focused: { _ in false }))
            XCTAssertEqual(tracker.selectedText(in: field, on: board, focused: { _ in true }), "test of rex pulling ")
            XCTAssertEqual(board.changeCount, version)
            v.flags = []
            try send(v)
            XCTAssertNil(tracker.selectedText(in: field, on: board, focused: { _ in true }))
        }
    }

    @MainActor
    func testRexAlreadyCopiedTheDragBeforeRewriteAndCannotCopyAgain() {
        let board = makePasteboard(containing: "prior clipboard")
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let selected = "test of rex pulling "
        XCTAssertEqual(selected.count, 20)
        board.clearContents()
        board.setString(selected, forType: .string)
        let copied = board.changeCount
        // An empty AX selection, unusable caret geometry and disabled Copy
        // must still respect the copy Rex made when the mouse went up.
        let gesture = RexCopyOnSelect(before: before)
        gesture.observe(copied)
        let received = gesture.read(on: board, isCurrent: { true })
        XCTAssertEqual(received, selected)
        XCTAssertGreaterThan(copied, before)
        XCTAssertEqual(board.changeCount, copied)
        XCTAssertEqual(board.string(forType: .string), selected)
    }

    @MainActor
    func testRexDelayedCopyCanOnlyBeUsedByTheSameGestureAndField() {
        let board = makePasteboard(containing: "prior clipboard")
        defer { board.releaseGlobally() }
        let started = ContinuousClock.now
        let gesture = RexCopyOnSelect(before: board.changeCount, released: started)
        gesture.observe(board.changeCount, at: started)
        XCTAssertNil(gesture.read(on: board, at: started, isCurrent: { true }))
        board.clearContents()
        board.setString("selected 👋", forType: .string)
        gesture.observe(board.changeCount, at: started + .milliseconds(120))
        XCTAssertNil(gesture.read(on: board, at: started + .seconds(1), isCurrent: { false }))
        XCTAssertEqual(gesture.read(on: board, at: started + .seconds(2), isCurrent: { true }), "selected 👋")
        XCTAssertNil(gesture.read(on: board, at: started + .seconds(31), isCurrent: { true }))
        board.clearContents()
        board.setString("newer copy", forType: .string)
        XCTAssertNil(gesture.read(on: board, at: started + .seconds(3), isCurrent: { true }))
        XCTAssertEqual(board.string(forType: .string), "newer copy")
    }

    @MainActor
    func testRexIgnoresAnUnrelatedWriteLongAfterTheDragOrTwoRapidCopies() {
        let board = makePasteboard(containing: "prior clipboard")
        defer { board.releaseGlobally() }
        let started = ContinuousClock.now
        let late = RexCopyOnSelect(before: board.changeCount, released: started)
        let rapid = RexCopyOnSelect(before: board.changeCount, released: started)
        board.clearContents()
        board.setString("unrelated", forType: .string)
        XCTAssertNil(late.read(on: board, at: started + .seconds(1), isCurrent: { true }))
        board.clearContents()
        board.setString("newer", forType: .string)
        XCTAssertNil(rapid.read(on: board, at: started + .milliseconds(90), isCurrent: { true }))
    }

    @MainActor
    func testRexMouseHighlightWithEmptyAXSelectionUsesOnlyFreshCopyAndRestoresRichData() async throws {
        let board = makePasteboard(containing: "old clipboard")
        defer { board.releaseGlobally() }
        let rich = Data(#"{\rtf1\ansi old clipboard}"#.utf8)
        board.setData(rich, forType: .rtf)
        let selected = "some words 👋"
        let captured = await RexSelection.capture(on: board, isCurrent: { true }) {
            board.clearContents()
            return board.setString(selected, forType: .string)
        }
        XCTAssertEqual(captured, selected)
        XCTAssertEqual(board.string(forType: .string), "old clipboard")
        XCTAssertEqual(board.data(forType: .rtf), rich)
    }

    @MainActor
    func testRexNeverUsesStaleClipboardOrCopiesAfterFocusChange() async {
        let board = makePasteboard(containing: "unrelated words")
        defer { board.releaseGlobally() }
        let original = board.changeCount
        let unavailable = await RexSelection.capture(on: board, isCurrent: { true }) { false }
        XCTAssertNil(unavailable)
        let unchanged = await RexSelection.capture(on: board, isCurrent: { true }) { true }
        XCTAssertNil(unchanged)
        let lost = await RexSelection.capture(on: board, isCurrent: { false }) {
            XCTFail("Focus already changed")
            return true
        }
        XCTAssertNil(lost)
        XCTAssertEqual(board.changeCount, original)
        var focused = true
        let moved = await RexSelection.capture(on: board, isCurrent: { focused }) {
            board.clearContents()
            focused = false
            return board.setString("fixture", forType: .string)
        }
        XCTAssertNil(moved)
        XCTAssertEqual(board.string(forType: .string), "unrelated words")
    }

    @MainActor
    func testRexNeverRestoresOverAnotherCopy() async {
        let board = makePasteboard(containing: "old")
        defer { board.releaseGlobally() }
        let captured = await RexSelection.capture(on: board, isCurrent: { true }) {
            for text in ["selection", "newer"] {
                board.clearContents()
                board.setString(text, forType: .string)
            }
            return true
        }
        XCTAssertNil(captured)
        XCTAssertEqual(board.string(forType: .string), "newer")
    }

    // MARK: - Helpers

    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "ClipboardFallbackTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suiteName)!, suiteName)
    }

    private func makePasteboard(containing text: String? = nil) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("PlumaTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        if let text {
            pasteboard.setString(text, forType: .string)
        }
        return pasteboard
    }
}

@MainActor
final class RewritePreviewTests: XCTestCase {
    private let original = "I just wanted to ask if we could meet at two."
    private let revised = "Can we meet at two?"
    private let selection = CGRect(x: 80, y: 300, width: 250, height: 20)

    func testOnlyPlainReturnAndEscapeAreConsumed() {
        XCTAssertEqual(RewritePreviewKey.action(keyCode: 36, flags: [], repeated: false), .replace)
        XCTAssertEqual(RewritePreviewKey.action(keyCode: 53, flags: [], repeated: false), .keep)
        for code: Int64 in [36, 53] {
            for flag: CGEventFlags in [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn] {
                XCTAssertEqual(RewritePreviewKey.action(keyCode: code, flags: flag, repeated: false), .pass)
            }
            XCTAssertEqual(RewritePreviewKey.action(keyCode: code, flags: [], repeated: true), .cancelAndPass)
        }
        XCTAssertEqual(RewritePreviewKey.action(keyCode: 0, flags: [], repeated: false), .cancelAndPass)
    }

    func testPositionFlipsNearBottomAndClampsToSecondaryDisplay() {
        let visible = CGRect(x: -1200, y: -100, width: 1200, height: 800)
        let size = CGSize(width: 285, height: 113)
        let below = RewriteFeedbackController.frame(
            for: size, selection: selection.offsetBy(dx: -1200, dy: 0), visible: visible
        )
        XCTAssertEqual(below.minX, -1120)
        XCTAssertLessThan(below.maxY, selection.minY)
        let above = RewriteFeedbackController.frame(
            for: size, selection: CGRect(x: -42, y: -70, width: 20, height: 20), visible: visible
        )
        XCTAssertGreaterThan(above.minY, -50)
        XCTAssertTrue(visible.contains(above))
    }

    func testPreviewRequiresExplicitConfirmationAndRevalidatesSelection() async {
        for (replace, current) in [(true, true), (false, true), (true, false)] {
            let feedback = RewriteFeedbackController()
            var valid = true
            let result = await feedback.confirmSelection(
                original: original, revised: revised, pipeline: "Shorten", selection: selection, pid: nil,
                isCurrent: { valid },
                showPanel: { panel in
                    XCTAssertFalse(panel.canBecomeKey)
                    XCTAssertFalse(panel.isVisible)
                    let buttons = panel.contentView?.subviews.compactMap { $0 as? NSButton }
                    guard let button = buttons?.first(where: { $0.title.hasPrefix(replace ? "Replace" : "Keep") })
                    else { XCTFail("Missing preview command"); feedback.dismiss(); return }
                    valid = current
                    button.performClick(nil)
                }
            )
            XCTAssertEqual(result, replace && current)
        }
    }

    func testMovingAwayAutomaticallyDismissesThePreview() async {
        let feedback = RewriteFeedbackController()
        var valid = true
        let result = await feedback.confirmSelection(
            original: original, revised: revised, pipeline: "Shorten", selection: selection, pid: nil,
            isCurrent: { valid }, showPanel: { _ in valid = false }
        )
        XCTAssertFalse(result)
    }

    func testCancellingARequestDismissesThePreview() async {
        let feedback = RewriteFeedbackController()
        let task = Task { @MainActor in
            await feedback.confirmSelection(
                original: original, revised: revised, pipeline: "Shorten", selection: selection, pid: nil,
                isCurrent: { true },
                showPanel: { _ in withUnsafeCurrentTask { $0?.cancel() } }
            )
        }
        let result = await task.value
        XCTAssertFalse(result)
    }

    func testDismissedPreviewCannotApproveItsReplacement() async {
        let feedback = RewriteFeedbackController()
        var oldButton: NSButton?
        let first = await feedback.confirmSelection(
            original: original, revised: revised, pipeline: "Shorten", selection: selection, pid: nil,
            isCurrent: { true },
            showPanel: { panel in
                oldButton = panel.contentView?.subviews.compactMap { $0 as? NSButton }
                    .first(where: { $0.title.hasPrefix("Replace") })
                feedback.dismiss()
            }
        )
        XCTAssertNotNil(oldButton)
        XCTAssertFalse(first)
        let second = await feedback.confirmSelection(
            original: revised, revised: original, pipeline: "Improve", selection: selection, pid: nil,
            isCurrent: { true },
            showPanel: { _ in
                oldButton?.performClick(nil)
                feedback.dismiss()
            }
        )
        XCTAssertFalse(second)
    }

    func testSelectionSuccessShowsAnUndoCommandWithoutStealingFocus() {
        let feedback = RewriteFeedbackController()
        feedback.showResult(
            original: original, revised: revised, pipeline: "Shorten", destination: "Selection updated",
            pasteHint: false, selection: selection, onUndo: { .restored },
            showPanel: { panel in
                guard let view = panel.contentView else { return XCTFail("Missing success card") }
                XCTAssertFalse(panel.canBecomeKey)
                XCTAssertTrue(view.subviews.compactMap { $0 as? NSButton }.contains { $0.title == "Undo" })
            }
        )
        feedback.dismiss()
    }

    func testReadonlyTerminalOffersCopyAndNeverPromisesReplacement() async {
        let feedback = RewriteFeedbackController()
        let confirmed = await feedback.confirmSelection(
            original: original, revised: revised, pipeline: "Shorten", selection: selection, pid: nil,
            copyOnly: true, isCurrent: { true },
            showPanel: { panel in
                defer { feedback.dismiss() }
                let buttons = panel.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
                XCTAssertFalse(buttons.contains { $0.title.hasPrefix("Replace") })
                buttons.first { $0.title.hasPrefix("Copy") }?.performClick(nil)
            }
        )
        XCTAssertTrue(confirmed)
    }

    func testOriginalPreviewAndLongTextLayout() async throws {
        let feedback = RewriteFeedbackController()
        for long in [false, true] {
            var image: Data?
            let result = await feedback.confirmSelection(
                original: original, revised: long ? String(repeating: revised + "\n", count: 24) : revised,
                pipeline: "Shorten", selection: selection, pid: nil,
                isCurrent: { true },
                showPanel: { panel in
                    defer { feedback.dismiss() }
                    guard let view = panel.contentView else { return XCTFail("Missing preview") }
                    view.layoutSubtreeIfNeeded()
                    XCTAssertEqual(view.bounds.width, long ? 388 : 285)
                    XCTAssertLessThanOrEqual(view.bounds.height, 283)
                    let labels = view.subviews.compactMap { $0 as? NSTextField }
                    let words = labels.first { $0.stringValue.contains(" words") }
                    XCTAssertEqual(words?.stringValue, long ? "11 → 120 words" : "11 → 5 words")
                    if let words { XCTAssertGreaterThanOrEqual(words.frame.width, words.intrinsicContentSize.width) }
                    let scroll = view.subviews.compactMap { $0 as? NSScrollView }.first
                    XCTAssertEqual(scroll != nil, long)
                    if let scroll {
                        XCTAssertGreaterThan(scroll.documentView?.frame.height ?? 0, scroll.frame.height)
                    }
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        image = rep.representation(using: .png, properties: [:])
                    }
                }
            )
            XCTAssertFalse(result)
            let data = try XCTUnwrap(image)
            XCTAssertGreaterThan(data.count, 1500)
            let render = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            render.name = long ? "Long rewrite" : "Selection preview"
            render.lifetime = .keepAlways
            add(render)
        }
    }
}
