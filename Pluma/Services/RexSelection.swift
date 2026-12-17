import AppKit
import ApplicationServices

// Some Rex builds expose only a caret for a mouse highlight. Recover the
// drag from the terminal's own position and UTF-16 range APIs. A redraw can
// change the scrollback offsets, so resolve both endpoints again on demand.
struct RexDrag {
    let start: CGPoint
    let end: CGPoint

    static func range(start: Int, end: Int) -> CFRange? {
        guard start >= 0, end >= 0, start != end else { return nil }
        return CFRange(location: min(start, end), length: max(start, end) - min(start, end))
    }

    static func boundary(at point: CGPoint, cell: CFRange, bounds: CGRect) -> Int? {
        guard cell.location >= 0, cell.length >= 0, cell.length <= Int.max - cell.location,
              !bounds.isEmpty, point.y >= bounds.minY, point.y < bounds.maxY,
              point.x >= bounds.minX, point.x <= bounds.maxX || cell.length == 0 else { return nil }
        return point.x < bounds.midX ? cell.location : cell.location + cell.length
    }

    func text(in element: AXUIElement) -> String? {
        func parameter(_ key: String, _ value: AXValue?) -> CFTypeRef? {
            var result: CFTypeRef?
            guard let value,
                  AXUIElementCopyParameterizedAttributeValue(
                    element, key as CFString, value, &result
                  ) == .success else { return nil }
            return result
        }
        func offset(_ point: CGPoint) -> Int? {
            var p = point
            var cell = CFRange()
            guard let raw = parameter(kAXRangeForPositionParameterizedAttribute, AXValueCreate(.cgPoint, &p)),
                  CFGetTypeID(raw) == AXValueGetTypeID(),
                  AXValueGetValue(raw as! AXValue, .cfRange, &cell),
                  let rect = AXCaretProbe(element: element).boundsForRange(cell) else { return nil }
            return Self.boundary(at: point, cell: cell, bounds: rect)
        }
        guard let frame = FocusedFieldTracker.frame(of: element), frame.contains(start), frame.contains(end),
              let a = offset(start), let b = offset(end),
              var range = Self.range(start: a, end: b),
              let text = parameter(kAXStringForRangeParameterizedAttribute, AXValueCreate(.cfRange, &range)) as? String,
              text.utf16.count == range.length, TextEnvelope(text) != nil else { return nil }
        return text
    }
}

@MainActor
final class RexDragTracker {
    private var activation: NSObjectProtocol?
    private var monitor: Any?
    private var startPoint: CGPoint?
    private var highlight: (element: AXUIElement, drag: RexDrag, fingerprint: Int, time: ContinuousClock.Instant)?

    func start(shortcut: @escaping @MainActor @Sendable () -> UInt32?) {
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.attach(shortcut: shortcut) }
        }
        attach(shortcut: shortcut)
    }

    isolated deinit {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func attach(shortcut: @escaping @MainActor @Sendable () -> UInt32?) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        startPoint = nil
        highlight = nil
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.superlogical.rex" else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .keyDown, UInt32(event.keyCode) == shortcut() { return }
                let start = self.startPoint
                self.startPoint = nil
                self.highlight = nil
                guard event.type == .leftMouseDown || event.type == .leftMouseUp,
                      let point = event.cgEvent?.location, event.clickCount == 1,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      let app = NSWorkspace.shared.frontmostApplication,
                      app.bundleIdentifier == "com.superlogical.rex" else { return }
                if event.type == .leftMouseDown { self.startPoint = point; return }
                guard let start, hypot(point.x - start.x, point.y - start.y) >= 4,
                      let element = AXFocus.focusedElement(), !AXFocus.isSecureTextField(element),
                      RexSelection.isTerminal(element, app: app) else { return }
                let drag = RexDrag(start: start, end: point)
                // Keep only a short-lived fingerprint, never the terminal text.
                guard let text = drag.text(in: element) else { return }
                self.highlight = (element, drag, text.hashValue, .now)
            }
        }
    }

    func selectedText(in element: AXUIElement) -> String? {
        guard let highlight, highlight.time.duration(to: .now) < .seconds(60),
              CFEqual(highlight.element, element), AXFocus.stillFocused(element),
              let text = highlight.drag.text(in: element),
              text.hashValue == highlight.fingerprint else { return nil }
        return text
    }
}

// Rex's highlight selects terminal cells for copying. Its AX insertion point
// can remain at the end of the draft. Never paste into that insertion point
// as a substitute for replacing the highlighted cells.
@MainActor
enum RexSelection {
    private static func attribute(_ key: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func isTerminal(_ element: AXUIElement, app: NSRunningApplication) -> Bool {
        guard app.bundleIdentifier == "com.superlogical.rex" else { return false }
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success && pid == app.processIdentifier
            && attribute(kAXRoleAttribute, of: element) as? String == kAXTextAreaRole
    }

    static func read(from element: AXUIElement, app: NSRunningApplication) async -> String? {
        func focused() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
                && AXFocus.stillFocused(element)
        }
        guard isTerminal(element, app: app), focused() else { return nil }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        guard let bar = attribute(kAXMenuBarAttribute, of: application),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        func children(of parent: AXUIElement) -> [AXUIElement] {
            attribute(kAXChildrenAttribute, of: parent) as? [AXUIElement] ?? []
        }
        // Invoke the app's Copy menu command directly. Sending a synthesized
        // control chord could interrupt a program or reach another terminal.
        for menu in children(of: bar as! AXUIElement) {
            guard let list = children(of: menu).first else { continue }
            for item in children(of: list) {
                guard attribute(kAXMenuItemCmdCharAttribute, of: item) as? String == "C",
                      attribute(kAXMenuItemCmdModifiersAttribute, of: item) as? Int == 0 else { continue }
                guard attribute(kAXEnabledAttribute, of: item) as? Bool == true else { return nil }
                return await capture(on: .general, isCurrent: focused) {
                    AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                }
            }
        }
        return nil
    }

    static func capture(on board: NSPasteboard, isCurrent: () -> Bool, copy: () -> Bool) async -> String? {
        guard isCurrent(), !Task.isCancelled, board.accessBehavior != .alwaysDeny else { return nil }
        let before = board.changeCount
        let previous = PasteboardSnapshot(board)
        guard previous.isComplete, isCurrent(), !Task.isCancelled, board.changeCount == before,
              copy() else { return nil }
        // A menu action can complete on the next turn of the host's run loop.
        // Require one fresh write. Never feed an old clipboard to the model.
        for _ in 0..<20 {
            guard board.changeCount == before else { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard board.changeCount == before + 1 else { return nil }
        let text = board.string(forType: .string)
        guard board.changeCount == before + 1, previous.restore(to: board),
              isCurrent(), !Task.isCancelled, let text, TextEnvelope(text) != nil else { return nil }
        return text
    }
}
