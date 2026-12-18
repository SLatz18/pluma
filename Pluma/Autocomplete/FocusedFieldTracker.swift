import AppKit
import ApplicationServices

struct FocusedFieldSnapshot {
    let element: AXUIElement
    let text: String
    let caretLocation: Int
    let caret: CaretGeometry?
    var isRex = false

    var textBeforeCaret: String {
        Self.prefix(in: text, selection: CFRange(location: caretLocation, length: 0), isRex: isRex) ?? ""
    }

    // Both observation and Tab revalidation must use the same coordinate
    // system. Rex exposes its whole terminal as one AXTextArea. A redraw
    // above the writer's prompt must never become model input or an edit.
    static func prefix(in text: String, selection: CFRange, isRex: Bool) -> String? {
        guard selection.length == 0, selection.location >= 0,
              selection.location <= text.utf16.count else { return nil }
        let prefix = (text as NSString).substring(to: selection.location)
        guard isRex else { return prefix }

        // Walk back only over indented continuations of the active prompt.
        // For a shell or other TUI without that prompt use just the caret line.
        func lastLine(in input: Substring) -> Substring {
            guard let newline = input.lastIndex(where: \.isNewline) else { return input }
            return input[input.index(after: newline)...]
        }
        let currentLine = lastLine(in: prefix[...])
        var line = currentLine
        while true {
            if line.hasPrefix("› ") || line.hasPrefix("❯ ") {
                return String(prefix[line.dropFirst(2).startIndex...])
            }
            if line == "›" || line == "❯" { return "" }
            guard line.hasPrefix("  "), line.startIndex > prefix.startIndex else {
                return String(currentLine)
            }
            line = lastLine(in: prefix[..<prefix.index(before: line.startIndex)])
        }
    }

    var ghostEligibility: GhostTextEligibility {
        .of(text: text, caretLocation: caretLocation)
    }
}

@MainActor
final class FocusedFieldTracker {
    var onSnapshot: ((FocusedFieldSnapshot?) -> Void)?

    private var appObserver: AXObserver?
    private var observedPID: pid_t = 0
    private var observingRex = false
    private var observedElement: AXUIElement?
    private var frontmostObserver: NSObjectProtocol?
    private var running = false
    private var focusRetry: Task<Void, Never>?

    // ComboBox covers rich web composers like Slack's, which report the
    // editable role as AXComboBox while still exposing value + selection.
    private static let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox"]

    func start() {
        guard !running else { return }
        running = true

        frontmostObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.attachToFrontmostApp()
            }
        }
        attachToFrontmostApp()
    }

    func stop() {
        running = false
        if let frontmostObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(frontmostObserver)
        }
        frontmostObserver = nil
        detachFromApp()
        onSnapshot?(nil)
    }

    // Chromium/Electron apps only build their accessibility tree after an
    // assistive client asks for it; these attributes are that ask.
    private static func nudgeAccessibilityTree(for appElement: AXUIElement) {
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            AXUIElementSetAttributeValue(appElement, attribute as CFString, kCFBooleanTrue)
        }
    }

    func reResolveFocus() {
        guard running else { return }
        guard observedPID == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            attachToFrontmostApp()
            return
        }
        focusChanged()
    }

    private func attachToFrontmostApp() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }

        if app.bundleIdentifier == Bundle.main.bundleIdentifier {
            detachFromApp()
            onSnapshot?(nil)
            return
        }

        DebugLog.log("attach: \(app.localizedName ?? app.bundleIdentifier ?? "?")")

        guard app.processIdentifier != observedPID else {
            focusChanged()
            return
        }

        detachFromApp()
        onSnapshot?(nil)

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<FocusedFieldTracker>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                tracker.handleAXNotification(notification as String, element: element)
            }
        }
        guard AXObserverCreate(app.processIdentifier, callback, &observer) == .success,
              let observer
        else { return }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        Self.nudgeAccessibilityTree(for: appElement)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(
            observer, appElement,
            kAXFocusedUIElementChangedNotification as CFString, refcon
        )

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )

        appObserver = observer
        observedPID = app.processIdentifier
        observingRex = app.bundleIdentifier == "com.superlogical.rex"
        focusChanged()
    }

    private func detachFromApp() {
        if let appObserver {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(appObserver),
                .defaultMode
            )
        }
        focusRetry?.cancel()
        appObserver = nil
        observedPID = 0
        observingRex = false
        observedElement = nil
    }

    private func handleAXNotification(_ notification: String, element: AXUIElement) {
        switch notification {
        case kAXFocusedUIElementChangedNotification:
            focusChanged()
        case kAXValueChangedNotification, kAXSelectedTextChangedNotification:
            // Notifications can arrive from fields observed earlier in a tab.
            guard let observedElement, CFEqual(element, observedElement) else { return }
            publishSnapshot(from: element)
        default:
            break
        }
    }

    // Re-read current focus, never a cached editor. Web fields often expose
    // their container briefly before the actual text control appears.
    private func retryFocus(_ attempt: Int) {
        guard attempt < 3 else { return }
        let pid = observedPID
        focusRetry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50 * (attempt + 1)))
            guard !Task.isCancelled, let self, running, observedPID == pid,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            focusChanged(attempt: attempt + 1)
        }
    }

    private func focusChanged(attempt: Int = 0) {
        focusRetry?.cancel()
        guard observedPID != 0 else { return }
        let appElement = AXUIElementCreateApplication(observedPID)

        var focusedValue: CFTypeRef?
        let readResult = AXUIElementCopyAttributeValue(
            appElement, kAXFocusedUIElementAttribute as CFString, &focusedValue
        )
        guard
            readResult == .success,
            let focusedValue,
            CFGetTypeID(focusedValue) == AXUIElementGetTypeID()
        else {
            retryFocus(attempt)
            DebugLog.log("no focused element (error \(readResult.rawValue))")
            observedElement = nil
            onSnapshot?(nil)
            return
        }

        let element = focusedValue as! AXUIElement
        guard Self.isEditableTextElement(element) else {
            var roleValue: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
            if let role = roleValue as? String, ["AXGroup", "AXWebArea"].contains(role) {
                retryFocus(attempt)
            }
            DebugLog.log("focused element not text: \(roleValue as? String ?? "?")")
            observedElement = nil
            onSnapshot?(nil)
            return
        }

        var roleValue: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
        DebugLog.log("focused text element: \(roleValue as? String ?? "?")")

        guard let appObserver else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(
            appObserver, element,
            kAXValueChangedNotification as CFString, refcon
        )
        AXObserverAddNotification(
            appObserver, element,
            kAXSelectedTextChangedNotification as CFString, refcon
        )

        observedElement = element
        publishSnapshot(from: element)
    }

    private func publishSnapshot(from element: AXUIElement?) {
        guard let element, let snapshot = makeSnapshot(from: element) else {
            onSnapshot?(nil)
            return
        }
        onSnapshot?(snapshot)
    }

    private static func isEditableTextElement(_ element: AXUIElement) -> Bool {
        var roleValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue) == .success,
            let role = roleValue as? String,
            textRoles.contains(role)
        else { return false }

        var subroleValue: CFTypeRef?
        if
            AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleValue) == .success,
            let subrole = subroleValue as? String,
            subrole == "AXSecureTextField"
        {
            return false
        }
        return true
    }

    private var lastLoggedRejection: String?

    private func logRejection(_ reason: String) {
        guard reason != lastLoggedRejection else { return }
        lastLoggedRejection = reason
        DebugLog.log("snapshot rejected: \(reason)", at: .verbose)
    }

    private func makeSnapshot(from element: AXUIElement) -> FocusedFieldSnapshot? {
        var textValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &textValue) == .success,
            let text = textValue as? String
        else {
            logRejection("no string value")
            return nil
        }

        var rangeValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &rangeValue
            ) == .success,
            let rangeValue,
            CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else {
            logRejection("no selection range")
            return nil
        }

        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection) else {
            logRejection("unreadable selection range")
            return nil
        }

        guard selection.length == 0 else {
            logRejection("selection not empty (\(selection.length) chars)")
            return nil
        }
        guard selection.location > 0, selection.location <= text.utf16.count else {
            logRejection("caret at start or outside text")
            return nil
        }

        lastLoggedRejection = nil
        return FocusedFieldSnapshot(
            element: element,
            text: text,
            caretLocation: selection.location,
            caret: Self.caretGeometry(for: element, location: selection.location),
            isRex: observingRex
        )
    }

    // Reads the field's text up to the caret; used to re-sync state to field
    // truth after insertions instead of assuming what landed.
    static func readPrefix(of element: AXUIElement, isRex: Bool) -> String? {
        var textValue: CFTypeRef?
        var rangeValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &textValue) == .success,
            let text = textValue as? String,
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &rangeValue
            ) == .success,
            let rangeValue,
            CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else { return nil }

        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection) else { return nil }
        return FocusedFieldSnapshot.prefix(in: text, selection: selection, isRex: isRex)
    }

    // Caret geometry from Chromium fields is unreliable — end-of-text carets
    // report a degenerate rect at the screen's bottom-left corner — so this
    // runs a ladder of probes rather than a single query. See CaretResolver.
    static func caretGeometry(for element: AXUIElement, location: Int) -> CaretGeometry? {
        let caret = CaretResolver.resolve(location: location, using: AXCaretProbe(element: element))
        // Autoclosure: at anything below verbose this whole string, and the
        // rect formatting inside it, is never built. It runs per keystroke.
        if let caret {
            DebugLog.log(
                "caret at \(location) via \(caret.source.title): \(Self.describe(caret.rect))",
                at: .verbose
            )
        } else {
            DebugLog.log("no caret geometry at \(location); falling back to the field", at: .verbose)
        }
        return caret
    }

    static func describe(_ rect: CGRect) -> String {
        "x \(Int(rect.minX)) y \(Int(rect.minY)) \(Int(rect.width))×\(Int(rect.height))"
    }

    // Where to put a chip when no probe could find the caret. Chromium-based
    // fields expose no caret geometry, but their own frame is still available,
    // and the bottom edge of a text field sits near the line being typed into.
    static func fieldEdgeAnchor(for element: AXUIElement) -> CGPoint? {
        guard let frame = frame(of: element), isPlausibleField(frame) else { return nil }
        DebugLog.log("anchoring inside field \(frame)", at: .verbose)
        // A tall field is a terminal or a text area, where the line being typed
        // is the last one, so sit just inside the bottom edge. A short field is
        // a one-liner, so sit just above it and clear of the text.
        // Deliberately no clamping to the primary screen: a field can live on a
        // display above or left of it, at negative coordinates.
        let y = frame.height >= 60 ? frame.maxY - 34 : frame.minY - 30
        return CGPoint(x: frame.minX + 8, y: y)
    }

    // Chromium apps put keyboard focus on a hidden proxy input a few points
    // across rather than on the visible text box, so a frame that small is a
    // decoy and drawing next to it is worse than not drawing at all.
    private static func isPlausibleField(_ frame: CGRect) -> Bool {
        frame.width >= 60 && frame.height >= 14
    }

    // A last anchor before the pointer, for a focused field too narrow for the
    // edge heuristic. A terminal TUI (Codex, and its kind) draws its own cursor
    // and answers no AXBoundsForRange, so the caret ladder comes up empty — but
    // it exposes the focused field as a single character cell sitting exactly at
    // that cursor. The cell's own frame is therefore the best caret we will get,
    // and sitting under it beats fleeing to the mouse, which points nowhere near
    // where the text will land.
    nonisolated static func caretCellAnchor(for element: AXUIElement) -> CGPoint? {
        guard let frame = frame(of: element) else { return nil }
        return caretCellAnchor(inFrame: frame)
    }

    // Pure half, so the cell-vs-garbage judgement can be tested without a live
    // element. One line high (not a zero/oversized garbage rect) and narrower
    // than a real field (which fieldEdgeAnchor already claims), with a finite
    // on-screen origin. Nonisolated to match frame(of:) — a pure geometry
    // decision that touches no tracker state.
    nonisolated static func caretCellAnchor(inFrame frame: CGRect) -> CGPoint? {
        guard
            frame.origin.x.isFinite, frame.origin.y.isFinite,
            (8..<400).contains(frame.height),
            (1..<60).contains(frame.width)
        else { return nil }
        return CGPoint(x: frame.minX, y: frame.maxY + 4)
    }

    // Nonisolated because AXCaretProbe reads it from outside the main actor;
    // it is a pure Accessibility round trip and touches no tracker state.
    nonisolated static func frame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
            let positionValue, let sizeValue,
            CFGetTypeID(positionValue) == AXValueGetTypeID(),
            CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }

        var origin = CGPoint.zero
        var size = CGSize.zero
        guard
            AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
            AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
