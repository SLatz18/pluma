import AppKit
import Foundation

extension Notification.Name {
    /// `pluma.ollamaModel` is one preference with two live owners (writing and
    /// dictation cleanup). Each owner posts on write and reloads on the peer's
    /// post, so both surfaces always show the stored value.
    static let ollamaModelDidChange = Notification.Name("pluma.ollamaModelDidChange")
}

@MainActor
final class RewriteViewModel: ObservableObject {
    @Published private(set) var provider: RewriteProviderChoice {
        didSet {
            if provider != oldValue {
                invalidateRewrite()
                invalidateStatus()
            }
        }
    }
    @Published private(set) var chain: [RewriteIntent] {
        didSet {
            if chain != oldValue {
                invalidateRewrite()
            }
        }
    }
    @Published private(set) var status: ProviderStatus = .checking
    @Published var inputText = "yo idk if u c the deck but ngl the numbers r kinda mid rn, lmk if u want me 2 fix em up b4 the meeting tmrw fr fr" {
        didSet {
            if inputText != oldValue {
                invalidateRewrite()
            }
        }
    }
    @Published var outputText = ""
    @Published var ollamaModel: String {
        didSet {
            if ollamaModel != oldValue {
                invalidateRewrite()
                invalidateStatus()
            }
        }
    }
    @Published private(set) var availableOllamaModels: [String] = []
    @Published private(set) var isRewriting = false
    @Published var errorMessage: String?

    private let defaults: UserDefaults

    private var statusID = UUID()
    private var rewriteID = UUID()
    private var activeTask: Task<String, Error>?
    private let fetchModels: @Sendable () async throws -> [String]

    init(
        defaults: UserDefaults = .standard,
        fetchModels: @escaping @Sendable () async throws -> [String] = { try await OllamaEngine().availableModels() }
    ) {
        self.fetchModels = fetchModels
        self.defaults = defaults
        provider = Preferences.provider(from: defaults)
        chain = Preferences.chain(from: defaults)
        ollamaModel = Preferences.ollamaModel(from: defaults)

        NotificationCenter.default.addObserver(
            forName: .ollamaModelDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard (notification.object as AnyObject?) !== self else { return }
            Task { @MainActor in
                guard let self else { return }
                let stored = Preferences.ollamaModel(from: self.defaults)
                if self.ollamaModel != stored {
                    self.ollamaModel = stored
                }
            }
        }
    }

    func selectProvider(_ newProvider: RewriteProviderChoice) {
        provider = newProvider
        defaults.set(newProvider.rawValue, forKey: Preferences.providerKey)
    }

    private func invalidateStatus() {
        let id = UUID()
        statusID = id
        status = .checking
        Task { [weak self] in
            guard let self, statusID == id else { return }
            await refreshStatus()
        }
    }

    // Tap order is run order; tapping a step that's in the chain pulls it
    // out. Empty is legal — the run surfaces say "pick a recipe" instead.
    func toggleInChain(_ intent: RewriteIntent) {
        if let index = chain.firstIndex(of: intent) {
            chain.remove(at: index)
        } else {
            chain.append(intent)
        }
        Preferences.saveChain(chain, to: defaults)
        outputText = ""
        errorMessage = nil
    }

    func removeFromChain(_ intent: RewriteIntent) {
        guard let index = chain.firstIndex(of: intent) else { return }
        chain.remove(at: index)
        Preferences.saveChain(chain, to: defaults)
        outputText = ""
        errorMessage = nil
    }

    /// Swaps a step with its neighbor so users can reorder without
    /// removing and re-adding. Out-of-range moves are no-ops.
    func moveInChain(_ intent: RewriteIntent, offset: Int) {
        guard let index = chain.firstIndex(of: intent) else { return }
        let target = index + offset
        guard chain.indices.contains(target) else { return }
        chain.swapAt(index, target)
        Preferences.saveChain(chain, to: defaults)
        outputText = ""
        errorMessage = nil
    }

    /// One word when it's a single recipe, the arrow pipeline otherwise —
    /// used anywhere the UI names what a run will do.
    var chainDisplay: String {
        chain.isEmpty ? "Pick a recipe" : chain.map(\.title).joined(separator: " → ")
    }

    var runLabel: String {
        switch chain.count {
        case 0: "Pick a recipe"
        case 1: chain[0].title
        default: "Run \(chain.count) steps"
        }
    }

    func setOllamaModel(_ model: String) {
        guard model != ollamaModel || defaults.string(forKey: Preferences.ollamaModelKey) != model else { return }
        ollamaModel = model
        defaults.set(model, forKey: Preferences.ollamaModelKey)
        NotificationCenter.default.post(name: .ollamaModelDidChange, object: self)
    }

    /// Picker source that always contains the stored value: a model the user
    /// chose that Ollama no longer lists must stay visible (and re-pickable),
    /// not render as a blank control.
    var ollamaModelOptions: [String] {
        if ollamaModel.isEmpty || availableOllamaModels.contains(ollamaModel) {
            return availableOllamaModels
        }
        return [ollamaModel] + availableOllamaModels
    }

    func refreshStatus() async {
        let id = UUID()
        statusID = id
        status = .checking

        switch provider {
        case .appleIntelligence:
            status = AppleIntelligenceEngine.status()
        case .ollama:
            do {
                let models = try await fetchModels()
                guard statusID == id, !Task.isCancelled else { return }
                availableOllamaModels = models

                guard let firstModel = models.first else {
                    status = ProviderStatus(
                        state: .waiting,
                        title: "No Ollama models",
                        detail: "Install one local model to continue.",
                        symbolName: "shippingbox"
                    )
                    return
                }

                // Seed an empty selection, but never replace one the user made:
                // dictation cleanup shares this preference, and clobbering it
                // from a status refresh silently changed models behind the user.
                if ollamaModel.isEmpty {
                    setOllamaModel(firstModel)
                }

                status = models.contains(ollamaModel)
                    ? ProviderStatus(
                        state: .ready,
                        title: "Ollama ready",
                        detail: ollamaModel,
                        symbolName: "desktopcomputer"
                    )
                    : ProviderStatus(
                        state: .waiting,
                        title: "Model not installed",
                        detail: "\(ollamaModel) isn't in Ollama's list. Pick an installed model.",
                        symbolName: "shippingbox"
                    )
            } catch {
                guard statusID == id, !Task.isCancelled else { return }
                availableOllamaModels = []
                status = ProviderStatus(
                    state: .unavailable,
                    title: "Ollama unavailable",
                    detail: error.localizedDescription,
                    symbolName: "desktopcomputer.trianglebadge.exclamationmark"
                )
            }
        }
    }

    var canRewrite: Bool {
        status.isReady && !isRewriting && !chain.isEmpty && TextEnvelope(inputText) != nil
    }

    private func invalidateRewrite() {
        rewriteID = UUID()
        activeTask?.cancel()
        activeTask = nil
        isRewriting = false
        outputText = ""
        errorMessage = nil
    }

    func rewrite() async {
        guard canRewrite, let source = TextEnvelope(inputText) else { return }
        invalidateRewrite()
        let id = rewriteID
        isRewriting = true
        let task = Task { [weak self, provider, chain, ollamaModel] in
            try Task.checkCancellation()
            let result = try await RewriteRunner.rewriteChain(
                provider: provider, steps: chain, text: source.body, ollamaModel: ollamaModel,
                onProgress: { progress in
                    guard let self, self.rewriteID == id, !Task.isCancelled else { return }
                    if case .stepFinished(_, _, let output) = progress {
                        self.outputText = output
                    }
                }
            )
            return try source.replacingBody(with: result)
        }
        activeTask = task
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard rewriteID == id else { return }
        activeTask = nil
        isRewriting = false
        guard !Task.isCancelled else { outputText = ""; return }
        switch result {
        case .success(let text): outputText = text
        case .failure(let error):
            outputText = ""
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }

    func copyOutput() {
        guard !outputText.isEmpty else { return }
        let board = NSPasteboard.general
        if !PasteboardSnapshot.replaceString(outputText, on: board, rollbackTo: PasteboardSnapshot(board)) {
            errorMessage = "Couldn’t copy the result. Check clipboard access and try again."
        }
    }

    func useOutputAsInput() {
        guard !outputText.isEmpty else { return }
        inputText = outputText
        outputText = ""
        errorMessage = nil
    }
}
