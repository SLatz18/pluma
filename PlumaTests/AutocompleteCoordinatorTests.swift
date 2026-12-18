import XCTest
import ApplicationServices
@testable import Pluma

final class AutocompleteCoordinatorTests: XCTestCase {
    func testRexRedrawsDoNotInvalidateTheWritersInput() {
        let field = AXUIElementCreateSystemWide()
        func snapshot(_ value: String, rex: Bool = true) -> FocusedFieldSnapshot {
            FocusedFieldSnapshot(element: field, text: value, caretLocation: value.utf16.count, caret: nil, isRex: rex)
        }
        let before = snapshot("Running 35s\n\n› Could you check the ")
        let after = snapshot("Output scrolled 👋\nRunning 36s\n\n› Could you check the nu")
        XCTAssertEqual(before.textBeforeCaret, "Could you check the ")
        XCTAssertEqual(AutocompleteCoordinator.typedSuffix(
            requestPrefix: before.textBeforeCaret, currentPrefix: after.textBeforeCaret
        ), "nu")
        XCTAssertEqual(snapshot("Status changed\n› ").textBeforeCaret, "")
        XCTAssertEqual(snapshot("Draft\n› example", rex: false).textBeforeCaret, "Draft\n› example")
        XCTAssertEqual(snapshot("old\n› Can you\n  check this").textBeforeCaret, "Can you\n  check this")
    }

    func testRexStaysWithinTheActivePromptOrLine() {
        let field = AXUIElementCreateSystemWide()
        func prefix(_ text: String, caret: Int? = nil) -> String {
            FocusedFieldSnapshot(element: field, text: text, caretLocation: caret ?? text.utf16.count,
                                 caret: nil, isRex: true).textBeforeCaret
        }
        XCTAssertEqual(prefix("› completed\noutput\n  current line"), "  current line")
        XCTAssertEqual(prefix("› old\n  line\n› new\n  line"), "new\n  line")
        XCTAssertEqual(prefix("last command\n"), "")
        XCTAssertEqual(prefix("last command\n›"), "")
        let draft = "👋 status\r\n› Could you check"
        XCTAssertEqual(prefix(draft + " this?\nfooter", caret: draft.utf16.count), "Could you check")
        XCTAssertEqual(prefix("› stale", caret: 80), "")
        XCTAssertEqual(prefix("output\n❯ draft in the other prompt"), "draft in the other prompt")
    }

    func testStaleOrSelectedRangesCannotValidateAnOffer() {
        let field = "scrollback\n› notes"
        XCTAssertNil(FocusedFieldSnapshot.prefix(in: field, selection: CFRange(location: 7, length: 3), isRex: true))
        XCTAssertNil(FocusedFieldSnapshot.prefix(in: field, selection: CFRange(location: -1, length: 0), isRex: false))
        XCTAssertNil(FocusedFieldSnapshot.prefix(in: field, selection: CFRange(location: 50, length: 0), isRex: true))
    }

    func testOnlyPlainTabShiftTabAndEscapeActOnOffers() {
        func action(_ key: Int64, shift: Bool = false, modified: Bool = false) -> AutocompleteCoordinator.OfferAction? {
            AutocompleteCoordinator.offerAction(keyCode: key, isShiftPressed: shift, hasOtherModifiers: modified)
        }
        XCTAssertEqual(action(48), .acceptWord)
        XCTAssertEqual(action(48, shift: true), .acceptAll)
        XCTAssertEqual(action(53), .dismiss)
        XCTAssertNil(action(48, modified: true))
        XCTAssertNil(action(48, shift: true, modified: true))
        XCTAssertNil(action(53, modified: true))
        XCTAssertNil(action(53, shift: true))
        XCTAssertNil(action(49))
    }

    @MainActor
    func testFallbackReadsAfterTheEditorReceivesTheKeys() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AutocompleteCoordinatorTests.fallback"))
        let coordinator = AutocompleteCoordinator(defaults: defaults)
        var value = "start"
        var reads = [String]()
        // The event tap runs before the editor updates its accessible text.
        for key in "ing" {
            coordinator.noteKeystroke { reads.append(value) }
            value.append(key)
        }
        XCTAssertTrue(reads.isEmpty)
        let deadline = ContinuousClock.now + .seconds(1)
        while reads.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(reads, ["starting"])
    }

    @MainActor
    private final class CompletionSpy: AIRequestSpying {
        var prompts = [String]()
        var holdFirst = false
        var held: CheckedContinuation<Void, Never>?
        func completionRequested(instructions: String, prompt: String) async throws -> String {
            prompts.append(prompt)
            if holdFirst, prompts.count == 1 {
                await withCheckedContinuation { held = $0 }
            }
            return "numbers tomorrow"
        }
        func cleanupRequested(directive: String, transcript: String) async throws -> String {
            throw CancellationError()
        }
        func rewriteRequested(system: String, prompt: String) async throws -> String {
            throw CancellationError()
        }
    }

    @MainActor
    func testDiagnosticsExcludeTypedTextAndSuggestedWords() async throws {
        let savedLevel = DebugLog.level
        defer { DebugLog.level = savedLevel }
        DebugLog.level = .verbose
        try await checkRequests(switchField: false)
        // Each coordinator opens a new diagnostics file on launch.
        let completionLog = try String(contentsOf: DebugLog.url, encoding: .utf8)
        let overlay = SuggestionOverlayController()
        defer { overlay.hide() }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AutocompleteCoordinatorTests.log"))
        let coordinator = AutocompleteCoordinator(defaults: defaults, overlay: overlay)
        coordinator.presentCorrection(
            SpellCorrectionOffer(misspelled: "pattrn", replacement: "pattern", wordLocation: 0, wordLength: 6),
            element: AXUIElementCreateSystemWide(),
            caret: CaretGeometry(rect: CGRect(x: 40, y: 100, width: 1, height: 17), source: .exactCaret)
        )
        let trace = try completionLog + String(contentsOf: DebugLog.url, encoding: .utf8)
        XCTAssertTrue(trace.contains("spell correction"))
        XCTAssertTrue(trace.contains("suggestion:"))
        for sample in ["Could you check", "numbers tomorrow", "pattrn", "pattern"] {
            XCTAssertFalse(trace.contains(sample), "Logged sample text: " + sample)
        }
    }

    @MainActor
    func testDivergingFromAnOfferStartsAFreshRequestWithoutAnExtraKey() async throws {
        try await checkRequests(switchField: false)
    }

    @MainActor
    func testPendingResponseFromPreviousFieldDoesNotBlockTheNewOne() async throws {
        try await checkRequests(switchField: true)
    }

    @MainActor
    private func checkRequests(switchField: Bool, name: String = #function) async throws {
        let suite = "AutocompleteCoordinatorTests.\(name)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        Preferences.setSpellCorrectionEnabled(false, to: defaults)
        let spy = CompletionSpy()
        spy.holdFirst = switchField
        let overlay = SuggestionOverlayController()
        let coordinator = AutocompleteCoordinator(defaults: defaults, overlay: overlay)
        coordinator.tuning.debounceMilliseconds = 150
        RewriteRunner.requestSpy = spy
        defer {
            spy.held?.resume()
            RewriteRunner.requestSpy = nil
            overlay.hide()
            defaults.removePersistentDomain(forName: suite)
        }
        let field = AXUIElementCreateSystemWide()
        let caret = CaretGeometry(rect: CGRect(x: 40, y: 100, width: 1, height: 17), source: .exactCaret)
        func update(_ value: String, in element: AXUIElement, until ready: () -> Bool) async throws {
            coordinator.updateField(FocusedFieldSnapshot(
                element: element, text: value, caretLocation: value.utf16.count, caret: caret, isRex: true
            ))
            let timeout = ContinuousClock.now + .seconds(2)
            while !ready(), ContinuousClock.now < timeout {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(ready())
        }
        try await update("first status\n› Could you check the ", in: field) {
            switchField ? spy.held != nil : overlay.owner == .autocomplete
        }
        let next = switchField ? AXUIElementCreateApplication(getpid()) : field
        try await update("next status\n› Could you check the latest ", in: next) {
            overlay.owner == .autocomplete
        }
        XCTAssertEqual(spy.prompts.count, 2)
        XCTAssertTrue(spy.prompts.last?.hasSuffix("Could you check the latest ") == true)
        XCTAssertFalse(spy.prompts.contains { $0.contains("status") })
    }

    func testStandaloneSingleLetterWordAcceptsAAndI() {
        XCTAssertTrue(AutocompleteCoordinator.isStandaloneSingleLetterWord("a"))
        XCTAssertTrue(AutocompleteCoordinator.isStandaloneSingleLetterWord("A"))
        XCTAssertTrue(AutocompleteCoordinator.isStandaloneSingleLetterWord("i"))
        XCTAssertTrue(AutocompleteCoordinator.isStandaloneSingleLetterWord("I"))
    }

    func testStandaloneSingleLetterWordRejectsOtherLetters() {
        let notWords: [Character] = ["y", "b", "n", "z", "x", "Y", "B"]
        for letter in notWords {
            XCTAssertFalse(
                AutocompleteCoordinator.isStandaloneSingleLetterWord(letter),
                "expected '\(letter)' to not be treated as a standalone word"
            )
        }
    }

    func testTrailingWordFragmentKeepsContractionsWhole() {
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("it's"), "it's")
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("Well don't"), "don't")
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("Sure, I'm"), "I'm")
        // The typographic apostrophe macOS smart quotes substitute in.
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("it’s"), "it’s")
    }

    func testTrailingWordFragmentReadsPlainWordsUnchanged() {
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("Can y"), "y")
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("the execu"), "execu")
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment(""), "")
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("end. "), "")
    }

    func testTrailingWordFragmentTrimsBoundaryApostrophes() {
        // An apostrophe before the word is a quotation mark, not part of it.
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("say 'hello"), "hello")
        XCTAssertEqual(AutocompleteCoordinator.trailingWordFragment("say ‘y"), "y")
    }
}
