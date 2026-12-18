import XCTest
import ApplicationServices
@testable import Pluma

/// Proves stacked directive cards survive the whole journey from UI state to
/// the actual provider request — not just prompt composition in isolation.
/// A spy installed on RewriteRunner captures the exact composed instructions
/// the engines would send, so a regression that drops the chain between the
/// coordinator/controller and the request fails here, without manual testing.
@MainActor
final class StackedChainRequestTests: XCTestCase {

    private final class SpyEngine: AIRequestSpying {
        var completionInstructions: String?
        var completionPrompt: String?
        var cleanupDirective: String?
        var cleanupTranscript: String?
        var onRewrite: (() -> Void)?
        var rewriteSystem: String?
        var rewritePrompt: String?

        func completionRequested(instructions: String, prompt: String) async throws -> String {
            completionInstructions = instructions
            completionPrompt = prompt
            return "spy completion"
        }

        func cleanupRequested(directive: String, transcript: String) async throws -> String {
            cleanupDirective = directive
            cleanupTranscript = transcript
            return "spy cleanup"
        }

        func rewriteRequested(system: String, prompt: String) async throws -> String {
            onRewrite?()
            rewriteSystem = system
            rewritePrompt = prompt
            return "spy rewrite"
        }
    }

    // A transcription engine that never touches the microphone; the dictation
    // test only exercises the cleanup path.
    private final class StubTranscriptionEngine: DictationTranscribing {
        var availability: TranscriptionAvailability = .ready
        var onAvailabilityChange: ((TranscriptionAvailability) -> Void)?
        var onVolatileText: ((String) -> Void)?

        func prepare() async {}
        func start(contextStrings: @Sendable () async -> [String]) async throws {}
        func stopCapture() -> Bool { false }
        func finish() async -> String { "" }
        func cancel() async {}
    }

    private var spy: SpyEngine!

    override func setUp() {
        super.setUp()
        spy = SpyEngine()
        RewriteRunner.requestSpy = spy
    }

    override func tearDown() {
        RewriteRunner.requestSpy = nil
        spy = nil
        super.tearDown()
    }

    private func readyModel(_ name: String = #function) async -> RewriteViewModel {
        let defaults = makeDefaults(name)
        defaults.set(RewriteProviderChoice.ollama.rawValue, forKey: Preferences.providerKey)
        defaults.set("local", forKey: Preferences.ollamaModelKey)
        let model = RewriteViewModel(defaults: defaults, fetchModels: { ["local"] })
        await model.refreshStatus()
        XCTAssertTrue(model.canRewrite)
        return model
    }

    func testReadinessAndChangedModelInvalidateTheRun() async {
        let model = await readyModel()
        model.inputText = "   "
        XCTAssertFalse(model.canRewrite)
        model.inputText = "hello"
        spy.onRewrite = {
            XCTAssertFalse(model.canRewrite)
            model.setOllamaModel("missing")
        }
        await model.rewrite()
        XCTAssertFalse(model.canRewrite)
        XCTAssertTrue(model.outputText.isEmpty)
        XCTAssertFalse(model.isRewriting)
        XCTAssertNotNil(spy.rewritePrompt)
    }

    func testDraftConflictDoesNotBlamePushToTalk() {
        let defaults = makeDefaults()
        defaults.set(false, forKey: Preferences.dictationEnabledKey)
        let controller = DictationController(defaults: defaults, engine: StubTranscriptionEngine())
        controller.recordDraftShortcut(.default)
        XCTAssertNil(controller.shortcutConflict)
        XCTAssertNotNil(controller.draftShortcutConflict)
        controller.recordDraftShortcut(controller.draftShortcut)
        XCTAssertNil(controller.draftShortcutConflict)
    }

    func testDictationDiscardsOutstandingOffer() {
        let defaults = makeDefaults()
        let overlay = SuggestionOverlayController()
        let coordinator = AutocompleteCoordinator(defaults: defaults, overlay: overlay)
        let offer = SpellCorrectionOffer(misspelled: "teh", replacement: "the", wordLocation: 0, wordLength: 3)
        coordinator.presentCorrection(offer, element: AXUIElementCreateSystemWide(),
                                      caret: CaretGeometry(rect: CGRect(x: 40, y: 100, width: 1, height: 17),
                                                           source: .exactCaret))
        XCTAssertEqual(coordinator.activeCorrection, offer)
        overlay.show(.dictation(transcript: "", anchor: .zero), from: .dictation)
        XCTAssertNil(coordinator.activeCorrection)
        XCTAssertEqual(overlay.owner, .dictation)
        overlay.hide()
    }

    func testOlderStatusCannotOverwriteNewerCatalog() async {
        actor Fetcher {
            var first: CheckedContinuation<[String], Never>?
            var started: Bool { first != nil }
            func models() async -> [String] {
                if first != nil { return ["local"] }
                return await withCheckedContinuation { first = $0 }
            }
            func finish() { first?.resume(returning: ["stale"]) }
        }
        let fetcher = Fetcher()
        let defaults = makeDefaults()
        defaults.set(RewriteProviderChoice.ollama.rawValue, forKey: Preferences.providerKey)
        defaults.set("local", forKey: Preferences.ollamaModelKey)
        let model = RewriteViewModel(defaults: defaults, fetchModels: { await fetcher.models() })
        let old = Task { await model.refreshStatus() }
        while !(await fetcher.started) { await Task.yield() }
        await model.refreshStatus()
        await fetcher.finish()
        await old.value
        XCTAssertEqual(model.availableOllamaModels, ["local"])
        XCTAssertTrue(model.canRewrite)
    }

    func testFocusRetriesBrieflyButNeverFollowsAnotherApp() async {
        var attempts = 0
        var pid: pid_t = 1
        let switched = await AXFocus.settledElement(frontmost: { pid }, read: {
            attempts += 1
            return nil
        }, pause: { pid = 2 })
        XCTAssertNil(switched)
        XCTAssertEqual(attempts, 1)

        attempts = 0
        let missing = await AXFocus.settledElement(frontmost: { 1 }, read: {
            attempts += 1
            return nil
        }, pause: {})
        XCTAssertNil(missing)
        XCTAssertEqual(attempts, 5)
    }

    func testPlaygroundExposesOnlyTheFinishedPipeline() async {
        let model = await readyModel()
        model.inputText = "\tOriginal\n"
        model.toggleInChain(.shorten)
        XCTAssertEqual(model.chain.count, 2)
        var calls = 0
        spy.onRewrite = {
            calls += 1
            XCTAssertTrue(model.isRewriting)
            XCTAssertTrue(model.outputText.isEmpty, "A partial rewrite cannot be copied or reused")
            model.useOutputAsInput()
        }
        await model.rewrite()
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(model.inputText, "\tOriginal\n")
        XCTAssertEqual(model.outputText, "\tspy rewrite\n")
    }

    func testChangedInputRejectsLateProgressAndResult() async {
        let model = await readyModel()
        spy.onRewrite = { model.inputText = "new draft" }
        await model.rewrite()
        XCTAssertEqual(model.inputText, "new draft")
        XCTAssertEqual(model.outputText, "")
        XCTAssertFalse(model.isRewriting)
        XCTAssertNil(model.errorMessage)
    }

    func testChangedRecipeRejectsLateResult() async {
        let model = await readyModel()
        spy.onRewrite = { model.toggleInChain(model.chain[0]) }
        await model.rewrite()
        XCTAssertTrue(model.outputText.isEmpty)
    }

    private func makeDefaults(_ name: String = #function) -> UserDefaults {
        let suite = "StackedChainRequestTests.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: Autocomplete: stacked cards reach the completion request

    func testStackedCompletionChainReachesTheRequest() async throws {
        let defaults = makeDefaults()
        defaults.set(false, forKey: Preferences.autocompleteEnabledKey)
        Preferences.saveCompletionChain([.shortCompletions, .fullSentences], to: defaults)

        let coordinator = AutocompleteCoordinator(defaults: defaults)
        XCTAssertEqual(coordinator.directiveChain, [.shortCompletions, .fullSentences])

        let output = try await coordinator.generateCompletion(
            provider: .appleIntelligence,
            context: "The meeting is scheduled for",
            surrounding: nil,
            conversation: nil,
            memory: nil,
            styleProfile: nil,
            ollamaModel: "llama3",
            sequence: 0,
            prefix: "The meeting is scheduled for"
        )

        XCTAssertEqual(output, "spy completion")
        let instructions = try XCTUnwrap(spy.completionInstructions)

        // The request carries the coordinator's own chain, byte for byte.
        XCTAssertEqual(
            instructions,
            PromptComposer.completionInstructions(
                styleProfile: nil,
                directives: [.shortCompletions, .fullSentences]
            )
        )

        // Both stacked cards appear, in tap order.
        let short = try XCTUnwrap(
            instructions.range(of: CompletionDirective.shortCompletions.promptDirective)
        )
        let full = try XCTUnwrap(
            instructions.range(of: CompletionDirective.fullSentences.promptDirective)
        )
        XCTAssertLessThan(short.lowerBound, full.lowerBound)

        let prompt = try XCTUnwrap(spy.completionPrompt)
        XCTAssertTrue(prompt.contains("The meeting is scheduled for"))
    }

    // MARK: Dictation: stacked cards reach the cleanup request

    func testStackedCleanupChainReachesTheRequest() async throws {
        let defaults = makeDefaults()
        defaults.set(false, forKey: Preferences.dictationEnabledKey)
        defaults.set(true, forKey: Preferences.dictationCleanupEnabledKey)
        Preferences.saveCleanupChain([.removeFiller, .bulletPoints], to: defaults)

        let controller = DictationController(
            defaults: defaults, engine: StubTranscriptionEngine()
        )
        XCTAssertEqual(controller.cleanupChain, [.removeFiller, .bulletPoints])

        let transcript = "um so first we ship the beta and uh then we gather feedback"
        let output = await controller.cleanedOutput(for: transcript)

        XCTAssertEqual(output, "spy cleanup")
        XCTAssertEqual(spy.cleanupTranscript, transcript)
        let directive = try XCTUnwrap(spy.cleanupDirective)

        // The request carries the controller's own chain, byte for byte.
        XCTAssertEqual(
            directive,
            PromptComposer.dictationDirective(
                for: transcript, directives: [.removeFiller, .bulletPoints]
            )
        )

        // Both stacked cards appear, in tap order.
        let filler = try XCTUnwrap(
            directive.range(of: CleanupDirective.removeFiller.promptDirective)
        )
        let bullets = try XCTUnwrap(
            directive.range(of: CleanupDirective.bulletPoints.promptDirective)
        )
        XCTAssertLessThan(filler.lowerBound, bullets.lowerBound)
    }

    // MARK: Cleanup off means no request at all

    func testCleanupDisabledNeverIssuesARequest() async {
        let defaults = makeDefaults()
        defaults.set(false, forKey: Preferences.dictationEnabledKey)
        defaults.set(false, forKey: Preferences.dictationCleanupEnabledKey)

        let controller = DictationController(
            defaults: defaults, engine: StubTranscriptionEngine()
        )

        let transcript = "um so first we ship the beta and uh then we gather feedback"
        let output = await controller.cleanedOutput(for: transcript)

        XCTAssertEqual(output, transcript)
        XCTAssertNil(spy.cleanupDirective)
    }
}
