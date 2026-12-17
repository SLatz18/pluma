import AppKit
import ApplicationServices

@MainActor
final class SelectionRewriteController: ObservableObject {
    @Published private(set) var shortcut: GlobalShortcut
    @Published private(set) var isWorking = false
    @Published private(set) var shortcutConflict: String?

    private let defaults: UserDefaults
    private let hotkey = HotkeyManager()
    private let dragTracker = RexDragTracker()
    private let overlay: SuggestionOverlayController
    private let feedback: RewriteFeedbackController

    init(
        defaults: UserDefaults = .standard,
        overlay: SuggestionOverlayController = SuggestionOverlayController(),
        feedback: RewriteFeedbackController = RewriteFeedbackController()
    ) {
        self.defaults = defaults
        self.overlay = overlay
        self.feedback = feedback
        shortcut = Preferences.globalShortcut(from: defaults)
        if !PlumaApp.isRunningTests {
            dragTracker.start { [weak self] in self?.shortcut.keyCode }
        }
        hotkey.onPress = { [weak self] slot in
            guard slot == .rewriteSelection else { return }
            Task { @MainActor [weak self] in
                await self?.rewriteSelection()
            }
        }
        shortcutConflict = hotkey.register(shortcut, in: .rewriteSelection)
        NotificationCenter.default.addObserver(
            forName: .capsShortcutsSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reloadShortcutFromPreferences()
            }
        }
    }

    private func reloadShortcutFromPreferences() {
        let updated = Preferences.globalShortcut(from: defaults)
        if let failure = hotkey.register(updated, in: .rewriteSelection) {
            shortcutConflict = failure
            return
        }
        shortcutConflict = nil
        shortcut = updated
    }

    func recordShortcut(_ newShortcut: GlobalShortcut) {
        guard let conflict = Preferences.conflictMessage(
            for: newShortcut, ignoring: .rewrite, from: defaults
        ) else {
            if let failure = hotkey.register(newShortcut, in: .rewriteSelection) {
                shortcutConflict = failure
                return
            }
            shortcutConflict = nil
            shortcut = newShortcut
            Preferences.saveGlobalShortcut(newShortcut, to: defaults)
            return
        }
        shortcutConflict = conflict
    }

    func clearShortcutConflict() {
        shortcutConflict = nil
    }

    private func settledSelection() async -> (AXUIElement, String, Bool)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        for attempt in 0...3 {
            guard !Task.isCancelled,
                  app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
            if let element = AXFocus.focusedElement() {
                guard !AXFocus.isSecureTextField(element) else { return nil }
                if let text = AXFocus.selectedText(of: element), TextEnvelope(text) != nil {
                    return (element, text, RexSelection.isTerminal(element, app: app))
                }
                if RexSelection.isTerminal(element, app: app) {
                    if let text = dragTracker.selectedText(in: element) {
                        return (element, text, true)
                    }
                    if let text = await RexSelection.read(from: element, app: app) {
                        DebugLog.log("rewrite: Rex Copy")
                        return (element, text, true)
                    }
                    return nil
                }
            }
            if attempt < 3 { try? await Task.sleep(for: .milliseconds(50)) }
        }
        return nil
    }

    private func rewriteSelection() async {
        guard !isWorking else { return }
        DebugLog.log("hotkey fired")

        guard AccessibilityPermission.shared.isTrusted else {
            DebugLog.log("rewrite blocked: not trusted", at: .quiet)
            flash(systemImage: "hand.raised", message: "pluma needs Accessibility access")
            return
        }

        isWorking = true
        defer { isWorking = false }
        guard let (element, rawText, copyOnly) = await settledSelection(),
              let selectedText = copyOnly ? RexSelection.promptText(rawText) : rawText else {
            DebugLog.log("rewrite: no focused element with a text selection")
            flash(systemImage: "text.cursor", message: "Select some text first")
            return
        }
        let originalRange = AXTextInsertion.selectedRange(of: element, expectedText: selectedText)
        let clipboardVersion = copyOnly ? NSPasteboard.general.changeCount : nil

        let chain = Preferences.chain(from: defaults)
        guard !chain.isEmpty else {
            flash(systemImage: "sparkles", message: "Pick a recipe on the Rewrite page first")
            return
        }

        DebugLog.log("rewrite start: \(selectedText.count) chars selected, chain \(chain.count) steps")
        let anchor = Self.selectionAnchor(of: element)
            ?? SuggestionOverlayController.mouseTopLeftPoint()
        overlay.show(
            .status(
                systemImage: "sparkles",
                message: "Rewriting…",
                tone: .accent,
                anchor: anchor
            ),
            from: .rewrite
        )

        do {
            let output = try await RewriteRunner.rewriteChain(
                provider: Preferences.provider(from: defaults),
                steps: chain,
                text: selectedText,
                ollamaModel: Preferences.ollamaModel(from: defaults),
                onProgress: { [overlay] progress in
                    guard case .starting(let step, let of, let intent) = progress, of > 1 else { return }
                    overlay.show(
                        .status(
                            systemImage: "sparkles",
                            message: "Rewriting \(step) of \(of) · \(intent.title)…",
                            tone: .accent,
                            anchor: anchor
                        ),
                        from: .rewrite
                    )
                }
            )
            try Task.checkCancellation()
            func selectionMatches() -> Bool {
                // A captured terminal selection is an immutable source. Only
                // Copy is offered, so no edit can target a different selection.
                if copyOnly { return true }
                return AXTextInsertion.matchesSelection(in: element, text: selectedText, range: originalRange)
            }
            guard AXFocus.stillFocused(element), selectionMatches() else {
                flash(systemImage: "text.cursor", message: "Selection changed. Select the text again.")
                return
            }
            guard output != selectedText else {
                flash(systemImage: "checkmark.circle", message: "Looks good already", tone: .neutral)
                return
            }
            let pipeline = chain.map(\.title).joined(separator: " → ")
            let selection = Self.previewRect(of: element, range: originalRange, fallback: anchor)
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            let confirmed = await overlay.withRewritePreview {
                await feedback.confirmSelection(
                    original: selectedText, revised: output, pipeline: pipeline, selection: selection, pid: pid,
                    copyOnly: copyOnly, isCurrent: { [overlay] in
                        overlay.owner == .rewrite && AXFocus.stillFocused(element) && selectionMatches()
                    }
                )
            }
            guard confirmed, !Task.isCancelled, AXFocus.stillFocused(element), selectionMatches() else { return }
            if let clipboardVersion {
                let board = NSPasteboard.general
                guard board.changeCount == clipboardVersion else {
                    flash(systemImage: "clipboard", message: "Clipboard changed. Try again.")
                    return
                }
                let previous = PasteboardSnapshot(board)
                guard previous.isComplete, board.changeCount == clipboardVersion,
                      PasteboardSnapshot.replaceString(output, on: board, rollbackTo: previous) else {
                    flash(systemImage: "clipboard", message: "Couldn’t copy the rewrite")
                    return
                }
                let copied = board.changeCount
                feedback.showResult(
                    original: selectedText, revised: output, pipeline: pipeline,
                    destination: "Copied rewrite", pasteHint: true,
                    onUndo: {
                        guard board.changeCount == copied else { return .contentChanged }
                        return previous.restore(to: board) ? .restored : .unavailable
                    }
                )
                return
            }
            if await AXTextInsertion.insert(output, into: element, selectionMatches: selectionMatches) {
                DebugLog.log("rewrite inserted OK")
                feedback.showResult(
                    original: selectedText,
                    revised: output,
                    pipeline: pipeline,
                    destination: "Selection updated",
                    pasteHint: false,
                    selection: selection,
                    onUndo: {
                        guard let originalRange else { return .unavailable }
                        let rewrittenRange = CFRange(
                            location: originalRange.location,
                            length: (output as NSString).length
                        )
                        switch await AXTextInsertion.replaceIfUnchanged(
                            range: rewrittenRange,
                            expectedText: output,
                            with: selectedText,
                            in: element
                        ) {
                        case .replaced:
                            return .restored
                        case .contentChanged:
                            return .contentChanged
                        case .unavailable:
                            return .unavailable
                        }
                    }
                )
            } else {
                DebugLog.log("rewrite insertion failed", at: .quiet)
                flash(
                    systemImage: "exclamationmark.triangle",
                    message: "This field rejected the edit",
                    tone: .failure
                )
            }
        } catch {
            DebugLog.log("rewrite failed: \(error.localizedDescription)", at: .quiet)
            flash(
                systemImage: "exclamationmark.triangle",
                message: error.localizedDescription,
                tone: .failure
            )
        }
    }

    private func flash(
        systemImage: String,
        message: String,
        tone: OverlayTone = .warning
    ) {
        overlay.flashAtMouse(systemImage: systemImage, message: message, tone: tone, from: .rewrite)
    }

    private static func previewRect(of element: AXUIElement, range: CFRange?, fallback: CGPoint) -> CGRect {
        var rect = CGRect(origin: fallback, size: .zero)
        if let range {
            let bounds = AXCaretProbe(element: element).boundsForRange(range)
            if let bounds, bounds.height > 0, bounds.minX.isFinite, bounds.maxY.isFinite {
                rect = bounds
            } else if let caret = FocusedFieldTracker.caretGeometry(for: element, location: range.location) {
                rect = caret.rect
            }
        }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    // Just below the start of the selection, so the progress chip never covers
    // the text being rewritten.
    private static func selectionAnchor(of element: AXUIElement) -> CGPoint? {
        var rangeValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &rangeValue
            ) == .success,
            let rangeValue,
            CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else { return nil }

        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection) else { return nil }

        guard
            let caret = FocusedFieldTracker.caretGeometry(for: element, location: selection.location)
        else { return FocusedFieldTracker.fieldEdgeAnchor(for: element) }
        return CGPoint(x: caret.rect.minX, y: caret.rect.maxY + 6)
    }
}
