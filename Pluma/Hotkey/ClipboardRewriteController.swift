import AppKit
import Foundation

/// The sandbox-legal universal flow (issue #12): the writer copies text, presses
/// the hotkey, pluma rewrites the clipboard in place, and they paste.
///
/// This is the second tier of issue #11's two-tier design. The first tier
/// (`SelectionRewriteController`) reads and writes the selection directly through
/// Accessibility, which is better when it works but fails in canvas-drawn and
/// Electron apps: Google Docs, Discord, some Chromium surfaces. Nothing here
/// touches Accessibility, so it works everywhere the writer can copy.
///
/// Ported from archive/pr-15-clipboard-flow. Two deliberate changes: the branch
/// registered its own parallel Carbon stack (`GlobalHotkey`,
/// `ClipboardHotkeyManager`), which duplicated `HotkeyManager` and would have
/// fought it for the same chord, so this uses the existing `.clipboardRewrite`
/// slot; and feedback stays in pure AppKit so it can safely share the current
/// overlay architecture (issues #13 and #16).
@MainActor
final class ClipboardRewriteController: ObservableObject {
    @Published private(set) var shortcut: GlobalShortcut
    @Published private(set) var isEnabled: Bool
    @Published private(set) var isWorking = false
    @Published private(set) var shortcutConflict: String?

    private let defaults: UserDefaults
    private let hotkey = HotkeyManager()
    private let overlay: SuggestionOverlayController
    private let feedback: RewriteFeedbackController
    private var debouncer = HotkeyDebouncer()

    private var rewriteTask: Task<Void, Never>?
    // A fresh copy of the same words is eligible for a new recipe.
    private var lastWriteChangeCount: Int?

    init(
        defaults: UserDefaults = .standard,
        overlay: SuggestionOverlayController = SuggestionOverlayController(),
        feedback: RewriteFeedbackController = RewriteFeedbackController()
    ) {
        self.defaults = defaults
        self.overlay = overlay
        self.feedback = feedback
        shortcut = Preferences.clipboardShortcut(from: defaults)
        isEnabled = Preferences.clipboardFallbackEnabled(from: defaults)

        hotkey.onPress = { [weak self] slot in
            guard slot == .clipboardRewrite, let self, self.isEnabled, self.rewriteTask == nil else { return }
            self.rewriteTask = Task { @MainActor [weak self] in
                defer { self?.rewriteTask = nil }
                await self?.rewriteClipboard()
            }
        }
        if isEnabled {
            shortcutConflict = hotkey.register(shortcut, in: .clipboardRewrite)
        }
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
        let updated = Preferences.clipboardShortcut(from: defaults)
        if isEnabled, let failure = hotkey.register(updated, in: .clipboardRewrite) {
            shortcutConflict = failure
            return
        }
        shortcutConflict = nil
        shortcut = updated
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        Preferences.setClipboardFallbackEnabled(enabled, to: defaults)
        if enabled {
            shortcutConflict = hotkey.register(shortcut, in: .clipboardRewrite)
        } else {
            rewriteTask?.cancel()
            hotkey.unregisterHotKey(.clipboardRewrite)
        }
    }

    func recordShortcut(_ newShortcut: GlobalShortcut) {
        guard let conflict = Self.conflict(for: newShortcut, defaults: defaults) else {
            if isEnabled, let failure = hotkey.register(newShortcut, in: .clipboardRewrite) {
                shortcutConflict = failure
                return
            }
            shortcutConflict = nil
            shortcut = newShortcut
            Preferences.saveClipboardShortcut(newShortcut, to: defaults)
            return
        }
        shortcutConflict = conflict
    }

    func clearShortcutConflict() {
        shortcutConflict = nil
    }

    // Carbon refuses the same chord twice in one process, so a collision would
    // leave one feature silently dead rather than erroring. Pure function of its
    // arguments, so nonisolated: nothing here touches actor state.
    nonisolated static func conflict(
        for shortcut: GlobalShortcut,
        defaults: UserDefaults
    ) -> String? {
        Preferences.conflictMessage(for: shortcut, ignoring: .clipboard, from: defaults)
    }

    nonisolated static func canSafelyRestoreClipboard(
        expectedChangeCount: Int?,
        currentChangeCount: Int
    ) -> Bool {
        expectedChangeCount == currentChangeCount
    }

    private func rewriteClipboard() async {
        // Carbon can deliver a held chord repeatedly; without this a long press
        // queues several rewrites of the same clipboard.
        guard debouncer.shouldFire() else { return }
        guard isEnabled, !Task.isCancelled, !isWorking else { return }
        DebugLog.log("clipboard hotkey fired")

        isWorking = true
        defer { isWorking = false }

        let originalChangeCount = NSPasteboard.general.changeCount
        let source: String
        do {
            source = try await PasteboardAccess.readString()
        } catch let error as PasteboardAccess.ReadError {
            DebugLog.log("clipboard read failed: \(error)", at: .quiet)
            if error == .accessDenied {
                PasteboardAccess.openPrivacySettings()
            }
            flash(systemImage: "clipboard", message: error.localizedDescription)
            return
        } catch {
            flash(systemImage: "clipboard", message: error.localizedDescription)
            return
        }

        guard !Task.isCancelled else { return }
        guard NSPasteboard.general.changeCount == originalChangeCount else {
            flash(systemImage: "clipboard", message: "Clipboard changed. Try again.")
            return
        }
        if isLastWrite(on: .general) {
            flash(
                systemImage: "checkmark.circle",
                message: "Already rewritten. Copy new text first.",
                tone: .neutral
            )
            return
        }

        let chain = Preferences.chain(from: defaults)
        guard !chain.isEmpty else {
            flash(systemImage: "slider.horizontal.3", message: "Pick at least one action first")
            return
        }

        let anchor = SuggestionOverlayController.mouseTopLeftPoint()
        overlay.show(
            .status(
                systemImage: "sparkles",
                message: "Rewriting clipboard…",
                tone: .accent,
                anchor: anchor
            ),
            from: .rewrite
        )

        do {
            let output = try await RewriteRunner.rewriteChain(
                provider: Preferences.provider(from: defaults),
                steps: chain,
                text: source,
                ollamaModel: Preferences.ollamaModel(from: defaults),
                onProgress: { [overlay] progress in
                    guard case .starting(let step, let of, let intent) = progress, of > 1 else {
                        return
                    }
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

            guard output != source else {
                flash(
                    systemImage: "checkmark.circle",
                    message: "Looks good already",
                    tone: .neutral
                )
                return
            }

            let change: ClipboardChange
            switch commitRewrite(output, replacing: source, expectedChangeCount: originalChangeCount, on: .general) {
            case .written(let result):
                change = result
            case .changed:
                flash(systemImage: "clipboard", message: "Clipboard changed. Try again.")
                return
            case .failed:
                flash(systemImage: "clipboard", message: "Couldn’t copy the rewrite. Check clipboard access.")
                return
            }
            overlay.hide(from: .rewrite)
            feedback.showResult(
                original: source,
                revised: output,
                pipeline: chain.map(\.title).joined(separator: " → "),
                destination: "Ready to paste",
                pasteHint: true,
                onUndo: { [weak self] in
                    self?.undo(change, on: .general) ?? .unavailable
                }
            )
        } catch is CancellationError {
            overlay.hide(from: .rewrite)
        } catch {
            DebugLog.log("clipboard rewrite failed: \(error.localizedDescription)", at: .quiet)
            flash(systemImage: "exclamationmark.triangle", message: error.localizedDescription)
        }
    }

    func isLastWrite(on board: NSPasteboard) -> Bool {
        board.changeCount == lastWriteChangeCount
    }

    // Only the visible feedback card holds the original pasteboard data.
    struct ClipboardChange {
        let original: PasteboardSnapshot
        let changeCount: Int
    }

    enum CommitResult {
        case written(ClipboardChange)
        case changed
        case failed
    }

    func commitRewrite(
        _ output: String, replacing source: String,
        expectedChangeCount: Int, on board: NSPasteboard
    ) -> CommitResult {
        // The model ran asynchronously. A newer copy, including an identical
        // string with different formatting, belongs to the writer.
        guard board.changeCount == expectedChangeCount, board.string(forType: .string) == source else {
            return .changed
        }
        let original = PasteboardSnapshot(board)
        guard board.changeCount == expectedChangeCount else { return .changed }
        guard !Task.isCancelled, PasteboardSnapshot.replaceString(output, on: board, rollbackTo: original) else {
            return .failed
        }
        let change = ClipboardChange(original: original, changeCount: board.changeCount)
        lastWriteChangeCount = change.changeCount
        return .written(change)
    }

    /// Restore all original representations, including rich text.
    func undo(_ change: ClipboardChange, on board: NSPasteboard) -> RewriteUndoResult {
        guard Self.canSafelyRestoreClipboard(
            expectedChangeCount: change.changeCount,
            currentChangeCount: board.changeCount
        ) else { return .contentChanged }
        let current = PasteboardSnapshot(board)
        guard board.changeCount == change.changeCount else { return .contentChanged }
        guard change.original.restore(to: board) else {
            current.restore(to: board)
            return .unavailable
        }
        lastWriteChangeCount = nil
        return .restored
    }

    private func flash(
        systemImage: String,
        message: String,
        tone: OverlayTone = .warning
    ) {
        overlay.flashAtMouse(systemImage: systemImage, message: message, tone: tone, from: .rewrite)
    }
}
