import AppKit
import ScreenCaptureKit
import Vision

// AX and ScreenCaptureKit both report window geometry in screen points.
// An app can own several windows with the same title or the same bounds.
// Never resolve an ambiguous match by z-order, size or a title alone.
struct ContextWindow: Equatable, Sendable {
    let pid: pid_t
    let frame: CGRect
    let title: String?

    func matchingIndex(in windows: [ContextWindow]) -> Int? {
        guard pid > 0, !frame.isEmpty, !frame.isInfinite else { return nil }
        let matches = windows.indices.filter {
            windows[$0].pid == pid && windows[$0].frame == frame
        }
        guard matches.count == 1, let index = matches.first,
              (windows[index].title ?? "") == (title ?? "") else { return nil }
        return index
    }
}

@MainActor
final class ScreenContextProvider {
    static let shared = ScreenContextProvider()

    private(set) var isPermitted: Bool
    private var monitorTask: Task<Void, Never>?

    var onChange: ((Bool) -> Void)?

    init() {
        isPermitted = CGPreflightScreenCaptureAccess()
    }

    func refresh() {
        let permitted = CGPreflightScreenCaptureAccess()
        guard permitted != isPermitted else { return }
        isPermitted = permitted
        onChange?(permitted)
    }

    func requestPermission() {
        CGRequestScreenCaptureAccess()
        openSystemSettings()
        refresh()
    }

    func openSystemSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            )
        else { return }
        NSWorkspace.shared.open(url)
    }

    func startMonitoring() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    // Runs off the main actor: capture plus OCR take a few hundred
    // milliseconds and must never stall the UI.
    @concurrent static func surroundingText(
        in target: ConversationContextProvider.Target
    ) async -> String? {
        guard CGPreflightScreenCaptureAccess(), let focused = target.geometry,
              await target.isCurrent() else { return nil }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true
            )
            let windows = content.windows.filter { $0.owningApplication?.processID == focused.pid }
            let candidates = windows.map {
                ContextWindow(pid: focused.pid, frame: $0.frame, title: $0.title)
            }
            guard let index = focused.matchingIndex(in: candidates), windows[index].windowLayer == 0,
                  await target.isCurrent() else { return nil }
            let window = windows[index]

            let scale: CGFloat = 2
            let configuration = SCStreamConfiguration()
            configuration.width = Int(window.frame.width * scale)
            configuration.height = Int(window.frame.height * scale)

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window),
                configuration: configuration
            )

            guard await target.isCurrent(), let text = try ocr(image),
                  await target.isCurrent() else { return nil }
            return text
        } catch {
            DebugLog.log("screen context failed: \(error.localizedDescription)", at: .quiet)
            return nil
        }
    }

    // Recognition bias wants discrete terms, not prose. Proper nouns and
    // unusual words are what the speech model gets wrong and what OCR is most
    // likely to have on screen, so keep those and drop ordinary vocabulary.
    nonisolated static func contextualStrings(from text: String) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []

        for token in text.components(separatedBy: tokenSeparators) {
            let term = token.trimmingCharacters(in: .punctuationCharacters)
            guard term.count >= 3, term.count <= 40 else { continue }
            guard term.rangeOfCharacter(from: .letters) != nil else { continue }
            guard let first = term.first else { continue }

            let isCapitalized = first.isUppercase
            let hasInnerCaps = term.dropFirst().contains { $0.isUppercase }
            let hasDigits = term.rangeOfCharacter(from: .decimalDigits) != nil
            guard isCapitalized || hasInnerCaps || hasDigits else { continue }
            guard !commonWords.contains(term.lowercased()) else { continue }

            guard seen.insert(term.lowercased()).inserted else { continue }
            terms.append(term)
            if terms.count >= maximumContextualStrings { break }
        }

        return terms
    }

    private nonisolated static let maximumContextualStrings = 60

    private nonisolated static let tokenSeparators = CharacterSet
        .whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "|/\\()[]{}<>,;:\"'“”‘’•…"))

    // Sentence-initial capitals make ordinary words look like proper nouns;
    // biasing toward these would waste the budget and skew common words.
    private nonisolated static let commonWords: Set<String> = [
        "the", "and", "but", "for", "with", "from", "this", "that", "these",
        "those", "you", "your", "our", "their", "they", "them", "there", "here",
        "what", "when", "where", "which", "who", "why", "how", "all", "any",
        "can", "will", "would", "should", "could", "have", "has", "had", "not",
        "are", "was", "were", "been", "being", "into", "out", "off", "over",
        "then", "than", "now", "new", "get", "got", "see", "say", "said",
        "hi", "hey", "hello", "thanks", "thank", "please", "sorry", "yes", "no",
        "one", "two", "three", "some", "more", "most", "other", "also", "just",
        "like", "want", "need", "make", "made", "know", "think", "let", "may",
        "sent", "reply", "inbox", "search", "menu", "file", "edit", "view",
        "window", "help", "done", "cancel", "close", "open", "save", "send"
    ]

    private nonisolated static func ocr(_ image: CGImage) throws -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        guard let results = request.results, !results.isEmpty else { return nil }
        let lines = results.compactMap { $0.topCandidates(1).first?.string }
        let full = lines.joined(separator: "\n")
        return String(full.suffix(1_200))
    }
}
