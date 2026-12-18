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

// Rex can copy on mouse-up, before the rewrite shortcut. Only remember
// the generation number. Read text on explicit rewrite, never while dragging.
@MainActor
final class RexCopyOnSelect {
    private let before: Int
    private let released: ContinuousClock.Instant
    private(set) var version: Int?

    init(before: Int, released: ContinuousClock.Instant = .now) {
        self.before = before
        self.released = released
    }

    // The app can publish the copy on either side of our mouse-up callback.
    // Never follow another write or adopt a change long after the gesture.
    func observe(_ count: Int, at now: ContinuousClock.Instant = .now) {
        guard version == nil, count == before + 1, now - released <= .milliseconds(500) else { return }
        version = count
    }

    func read(on board: NSPasteboard, at now: ContinuousClock.Instant = .now,
              isCurrent: () -> Bool) -> String? {
        guard now - released <= .seconds(30), !Task.isCancelled, isCurrent() else { return nil }
        observe(board.changeCount, at: now)
        guard let version, board.changeCount == version, board.accessBehavior != .alwaysDeny,
              board.types?.contains(.string) == true,
              let text = board.string(forType: .string), TextEnvelope(text) != nil,
              board.changeCount == version, isCurrent(), !Task.isCancelled else { return nil }
        return text
    }
}

@MainActor
final class RexDragTracker {
    private var activation: NSObjectProtocol?
    private var monitor: Any?
    private var startPoint: (position: CGPoint, version: Int, sawDown: Bool)?
    private var highlight: (element: AXUIElement, drag: RexDrag, fingerprint: Int?, time: ContinuousClock.Instant)?
    private var autoCopy: RexCopyOnSelect?
    private var observation: Task<Void, Never>?

    func start(shortcut: @escaping @MainActor @Sendable () -> UInt32?) {
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.attach(shortcut: shortcut) }
        }
        attach(shortcut: shortcut)
    }

    isolated deinit {
        observation?.cancel()
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func clear() {
        observation?.cancel()
        observation = nil
        autoCopy = nil
        startPoint = nil
        highlight = nil
    }

    private func attach(shortcut: @escaping @MainActor @Sendable () -> UInt32?) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        clear()
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.superlogical.rex" else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.handle(event, shortcut: shortcut(), on: .general) {
                    guard let app = NSWorkspace.shared.frontmostApplication,
                          app.bundleIdentifier == "com.superlogical.rex",
                          let element = AXFocus.focusedElement(), !AXFocus.isSecureTextField(element),
                          RexSelection.isTerminal(element, app: app) else { return nil }
                    return element
                }
            }
        }
        DebugLog.log("Rex selection monitor: \(monitor == nil ? "unavailable" : "ready")", at: .verbose)
    }

    func handle(_ event: NSEvent, shortcut: UInt32?, on board: NSPasteboard, terminal: () -> AXUIElement?) {
        if event.type == .keyDown, UInt32(event.keyCode) == shortcut,
           !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty { return }
        if event.type == .leftMouseDragged, startPoint != nil { return }
        let start = startPoint
        clear()
        guard event.type == .leftMouseDown || event.type == .leftMouseUp || event.type == .leftMouseDragged,
              let point = event.cgEvent?.location else { return }
        if event.type != .leftMouseUp {
            // The click that activates Rex can precede monitor installation.
            // A drag already in progress can still establish a clipboard baseline.
            startPoint = (point, board.changeCount, event.type == .leftMouseDown)
            return
        }
        guard let start, hypot(point.x - start.position.x, point.y - start.position.y) >= 4,
              let element = terminal() else { return }
        let now = ContinuousClock.now
        let copy = RexCopyOnSelect(before: start.version, released: now)
        copy.observe(board.changeCount)
        autoCopy = copy
        let drag = RexDrag(start: start.position, end: point)
        // Endpoint estimation is optional. Failure to map a terminal cell
        // must never discard the copy that came with this gesture.
        let estimate = copy.version == nil && start.sawDown ? drag.text(in: element)?.hashValue : nil
        highlight = (element, drag, estimate, now)
        DebugLog.log("Rex drag: copy=\(copy.version != nil) geometry=\(estimate != nil)", at: .verbose)
        guard copy.version == nil else { return }
        observation = Task {
            for _ in 0..<20 {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                copy.observe(board.changeCount)
                if copy.version != nil {
                    DebugLog.log("Rex drag: delayed copy", at: .verbose)
                    return
                }
            }
        }
    }

    func selectedText(in element: AXUIElement, on board: NSPasteboard = .general,
                      focused: (AXUIElement) -> Bool = AXFocus.stillFocused) -> String? {
        guard let highlight, highlight.time.duration(to: .now) < .seconds(60),
              CFEqual(highlight.element, element), focused(element) else { return nil }
        if let text = autoCopy?.read(on: board, isCurrent: {
            self.highlight?.time == highlight.time && focused(element)
        }) {
            DebugLog.log("rewrite: Rex copy on select")
            return text
        }
        guard let fingerprint = highlight.fingerprint,
              let text = highlight.drag.text(in: element), text.hashValue == fingerprint else { return nil }
        DebugLog.log("rewrite: Rex drag geometry")
        return text
    }
}

// Rex's highlight selects terminal cells for copying. Its AX insertion point
// can remain at the end of the draft. Never paste into that insertion point
// as a substitute for replacing the highlighted cells.
@MainActor
enum RexSelection {
    // Dragging from the gutter can include the prompt itself. Remove just
    // the leading terminal marker, keeping indentation in the actual draft.
    static func promptText(_ text: String) -> String? {
        let line = text.drop(while: { $0 == " " || $0 == "\t" })
        guard line.hasPrefix("❯ ") || line.hasPrefix("› ") else { return text }
        let draft = String(line.dropFirst(2))
        return TextEnvelope(draft) == nil ? nil : draft
    }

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
