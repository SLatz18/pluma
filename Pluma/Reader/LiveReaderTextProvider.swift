import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

@MainActor
protocol ReaderTextProviding {
    func currentSource(isCurrent: @MainActor () -> Bool) async -> ReaderTextSource
}

enum ReaderFocusSnapshot {
    case accessibilityDenied, secureField, unknown
    case focused(selectedText: String?, stillFocused: @MainActor () -> Bool)
}

@MainActor
protocol ReaderFocusReading {
    func currentSnapshot() -> ReaderFocusSnapshot
}

@MainActor
protocol ReaderSelectionCopying {
    func copySelectedText(isCurrent: @MainActor () -> Bool) async -> ReaderTextSource
}

struct SystemReaderFocusReader: ReaderFocusReading {
    func currentSnapshot() -> ReaderFocusSnapshot {
        guard AccessibilityPermission.shared.isTrusted else { return .accessibilityDenied }
        guard let target = Target.current() else { return .unknown }
        guard let secure = target.isSecure else { return .unknown }
        guard !secure else { return .secureField }
        return .focused(selectedText: AXFocus.selectedText(of: target.element)) {
            guard AccessibilityPermission.shared.isTrusted, let now = Target.current() else {
                return false
            }
            return now.pid == target.pid && CFEqual(now.window, target.window)
                && CFEqual(now.element, target.element) && now.isSecure == false
        }
    }

    @MainActor
    private struct Target {
        let pid: pid_t
        let window: AXUIElement
        let element: AXUIElement

        static func current() -> Self? {
            var pid: pid_t = 0
            var window: CFTypeRef?
            guard let element = AXFocus.focusedElement(),
                  AXUIElementGetPid(element, &pid) == .success,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  AXUIElementCopyAttributeValue(
                      AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString, &window
                  ) == .success, let window, CFGetTypeID(window) == AXUIElementGetTypeID()
            else { return nil }
            return Self(pid: pid, window: window as! AXUIElement, element: element)
        }

        // No subrole is normal for many controls. A failed AX query is not
        // evidence of a safe field, so abort before requesting selected text.
        var isSecure: Bool? {
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) {
            case .success: return (value as? String).map { $0 == "AXSecureTextField" }
            case .attributeUnsupported, .noValue: return false
            default: return nil
            }
        }
    }
}

/// Chromium editors such as Google Docs do not expose selected text through
/// Accessibility. Copy the live selection, read it, then restore the user's
/// previous clipboard so Reader behaves like the native-app path.
struct SystemReaderSelectionCopier: ReaderSelectionCopying {
    private static let shortcutModifierMask: CGEventFlags = [
        .maskControl,
        .maskAlternate,
        .maskCommand,
        .maskShift
    ]
    private static let modifierReleaseTimeout: Duration = .seconds(2)
    private static let modifierPollInterval: Duration = .milliseconds(10)

    func copySelectedText(isCurrent: @MainActor () -> Bool) async -> ReaderTextSource {
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        // Do not turn the initiating Hyper chord into Hyper-C. Recheck the
        // original target after the wait and after snapshotting promised data.
        guard await waitForShortcutModifiersToRelease(isCurrent: isCurrent),
              isCurrent(), pasteboard.accessBehavior != .alwaysDeny,
              pasteboard.changeCount == before else { return .empty }
        let previous = PasteboardSnapshot(pasteboard)
        guard previous.isComplete, isCurrent(), pasteboard.changeCount == before,
              postCopyShortcut() else { return .empty }

        try? await Task.sleep(for: .milliseconds(200))
        let mayRead = isCurrent() && pasteboard.accessBehavior != .alwaysDeny
        let after = pasteboard.changeCount
        if after == before {
            guard mayRead else { return .empty }
            // Only an unchanged pasteboard after a completed Copy attempt
            // permits the intentional clipboard fallback.
            let clipboard = pasteboard.string(forType: .string)
            guard isCurrent(), pasteboard.changeCount == before else { return .empty }
            return .resolve(isSecureField: false, selectedText: nil, clipboardText: clipboard)
        }

        // As in RexSelection, require a single fresh write. If ownership
        // changed again during capture, leave the user's newer copy alone.
        guard after == before + 1 else { return .empty }
        // Even if Reader stopped after posting Copy, put the old contents
        // back without reading the cancelled selection.
        let text = mayRead ? pasteboard.string(forType: .string) : nil
        guard pasteboard.changeCount == after, previous.restore(to: pasteboard),
              mayRead, isCurrent() else { return .empty }
        return .resolve(isSecureField: false, selectedText: text, clipboardText: nil)
    }

    static func hasHeldShortcutModifiers(_ flags: CGEventFlags) -> Bool {
        !flags.intersection(shortcutModifierMask).isEmpty
    }

    @MainActor
    private func waitForShortcutModifiersToRelease(isCurrent: @MainActor () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let started = clock.now
        let deadline = started.advanced(by: Self.modifierReleaseTimeout)

        while Self.hasHeldShortcutModifiers(CGEventSource.flagsState(.hidSystemState))
            || CapsLockExpander.shared.isCapsChordHeld {
            guard clock.now < deadline, isCurrent() else { return false }
            try? await Task.sleep(for: Self.modifierPollInterval)
        }
        let waited = started.duration(to: clock.now)
        if waited > .milliseconds(20) {
            DebugLog.log("reader copy: waited \(waited) for chord release")
        }
        return true
    }

    private func postCopyShortcut() -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard
            let keyDown = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(kVK_ANSI_C),
                keyDown: true
            ),
            let keyUp = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(kVK_ANSI_C),
                keyDown: false
            )
        else { return false }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        // Marked so our own Caps tap and edit monitors leave these alone.
        SyntheticEventMarker.mark(keyDown)
        SyntheticEventMarker.mark(keyUp)
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}

/// Live path: Accessibility selection, copied live selection, then the
/// clipboard. Password fields refuse every source. When Accessibility is not
/// trusted, stop instead of presenting unrelated clipboard text as a selection.
struct LiveReaderTextProvider: ReaderTextProviding {
    private let focusReader: any ReaderFocusReading
    private let selectionCopier: any ReaderSelectionCopying

    init(
        focusReader: any ReaderFocusReading = SystemReaderFocusReader(),
        selectionCopier: any ReaderSelectionCopying = SystemReaderSelectionCopier()
    ) {
        self.focusReader = focusReader
        self.selectionCopier = selectionCopier
    }

    func currentSource(isCurrent: @MainActor () -> Bool = { true }) async -> ReaderTextSource {
        guard isCurrent() else { return .empty }
        switch focusReader.currentSnapshot() {
        case .accessibilityDenied: return .accessibilityDenied
        case .secureField: return .secureField
        case .unknown: return .empty
        case .focused(let selected, let stillFocused):
            guard isCurrent(), stillFocused() else { return .empty }
            if let selected, !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .selection(selected)
            }
            let source = await selectionCopier.copySelectedText {
                isCurrent() && stillFocused()
            }
            guard isCurrent(), stillFocused() else { return .empty }
            return source
        }
    }
}
