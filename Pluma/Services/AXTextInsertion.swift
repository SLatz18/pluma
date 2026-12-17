import AppKit
import ApplicationServices

@MainActor
enum AXTextInsertion {
    enum GuardedReplacementResult: Equatable {
        case replaced
        case contentChanged
        case unavailable
    }

    static func insert(
        _ text: String, into element: AXUIElement,
        selectionMatches: () -> Bool = { true }
    ) async -> Bool {
        let wrote = AXUIElementSetAttributeValue(
            element, kAXSelectedTextAttribute as CFString, text as CFString
        ) == .success

        return await finishInsertion(
            wrote: wrote,
            confirm: { await confirmInsertion(of: text, into: element) },
            stillFocused: { AXFocus.stillFocused(element) },
            selectionMatches: selectionMatches,
            pasteFallback: { paste(text) }
        )
    }

    static func finishInsertion(
        wrote: Bool, confirm: () async -> Bool, stillFocused: () -> Bool,
        selectionMatches: () -> Bool, pasteFallback: () -> Bool
    ) async -> Bool {
        // Chromium web fields report success on AX writes they silently
        // ignore, so a "successful" write still needs verification.
        if wrote, await confirm() {
            return true
        }
        // The writer can select different text in the same field during
        // verification. Revalidate the selection before synthesizing a paste.
        guard !Task.isCancelled, stillFocused(), selectionMatches() else { return false }
        if wrote {
            DebugLog.log("direct AX write had no effect; falling back to paste")
        }
        return pasteFallback()
    }

    static func matchesSelection(in element: AXUIElement, text: String, range: CFRange?) -> Bool {
        guard AXFocus.selectedText(of: element) == text else { return false }
        guard let range else { return true }
        return selectedRange(of: element, expectedText: text)?.location == range.location
    }

    static func selectedRange(of element: AXUIElement, expectedText: String) -> CFRange? {
        var rangeValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &rangeValue
            ) == .success,
            let rangeValue,
            CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else { return nil }

        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) else { return nil }
        guard range.location >= 0, range.length == (expectedText as NSString).length else { return nil }
        return range
    }

    // Selects an absolute UTF-16 range, then writes through the same path as a
    // caret insert — selected text is replaced rather than appended.
    static func replace(
        range: CFRange,
        with text: String,
        in element: AXUIElement,
        expectedSelection: String? = nil
    ) async -> Bool {
        var mutableRange = range
        guard let axRange = AXValueCreate(.cfRange, &mutableRange) else { return false }
        guard
            AXUIElementSetAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, axRange
            ) == .success
        else {
            DebugLog.log("failed to select range for replace", at: .quiet)
            return false
        }
        guard let expectedSelection else { return await insert(text, into: element) }
        func selectionMatches() -> Bool {
            matchesSelection(in: element, text: expectedSelection, range: range)
        }
        guard AXFocus.stillFocused(element), selectionMatches() else { return false }
        return await insert(text, into: element, selectionMatches: selectionMatches)
    }

    /// Undo must not overwrite edits made after pluma's rewrite. Read the
    /// field's current value and replace only when the exact rewritten slice is
    /// still present at the original location. Unreadable fields fail closed.
    static func replaceIfUnchanged(
        range: CFRange,
        expectedText: String,
        with replacement: String,
        in element: AXUIElement
    ) async -> GuardedReplacementResult {
        guard !Task.isCancelled, AXFocus.stillFocused(element) else { return .unavailable }
        var valueRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXValueAttribute as CFString, &valueRef
            ) == .success,
            let value = valueRef as? String
        else { return .unavailable }

        guard currentText(in: value, range: range) == expectedText else {
            return .contentChanged
        }
        return await replace(range: range, with: replacement, in: element, expectedSelection: expectedText)
            ? .replaced : .unavailable
    }

    nonisolated static func currentText(in value: String, range: CFRange) -> String? {
        let nsValue = value as NSString
        guard
            range.location >= 0,
            range.length >= 0,
            range.location <= nsValue.length,
            range.length <= nsValue.length - range.location
        else { return nil }
        return nsValue.substring(with: NSRange(location: range.location, length: range.length))
    }

    private static func confirmInsertion(of text: String, into element: AXUIElement) async -> Bool {
        for attempt in 0...1 {
            if checkInsertion(of: text, into: element) { return true }
            if attempt == 0 {
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        return false
    }

    // Verifies the text immediately before the caret now matches what was
    // inserted. Unreadable fields are trusted rather than double-inserted.
    private static func checkInsertion(of text: String, into element: AXUIElement) -> Bool {
        var valueRef: CFTypeRef?
        var rangeRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
            let value = valueRef as? String,
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &rangeRef
            ) == .success,
            let rangeRef,
            CFGetTypeID(rangeRef) == AXValueGetTypeID()
        else { return true }

        var selection = CFRange()
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &selection) else { return true }

        let nsValue = value as NSString
        let insertedLength = (text as NSString).length
        let start = selection.location - insertedLength
        guard start >= 0, selection.location <= nsValue.length else { return false }

        let slice = nsValue.substring(with: NSRange(location: start, length: insertedLength))
        return slice.compare(text, options: .caseInsensitive) == .orderedSame
    }

    // Paste cycles are burst-aware: rapid sequential accepts must not let one
    // cycle's delayed clipboard restore clobber the next cycle's paste.
    private static var savedClipboard: PasteboardSnapshot?
    private static var lastPasteChange: Int?
    private static var restoreTask: Task<Void, Never>?

    private static func paste(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        let source = CGEventSource(stateID: .hidSystemState)
        guard
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        else { return false }

        if savedClipboard == nil || lastPasteChange != pasteboard.changeCount {
            savedClipboard = PasteboardSnapshot(pasteboard)
        }
        restoreTask?.cancel()
        guard PasteboardSnapshot.replaceString(text, on: pasteboard, rollbackTo: savedClipboard) else {
            savedClipboard = nil
            return false
        }
        lastPasteChange = pasteboard.changeCount
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        // Marked so our own Caps tap and edit monitors leave these alone —
        // an unmarked ⌘V wiped dictation's spacing memory right after every
        // paste-fallback insertion.
        SyntheticEventMarker.mark(keyDown)
        SyntheticEventMarker.mark(keyUp)
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)

        restoreTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            if lastPasteChange == pasteboard.changeCount {
                savedClipboard?.restore(to: pasteboard)
            }
            lastPasteChange = nil
            savedClipboard = nil
        }
        return true
    }
}
