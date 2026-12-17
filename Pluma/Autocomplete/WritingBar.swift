import AppKit

// The popup shares one nonactivating window with its controls. Writers
// who choose inline suggestions see only the controls in this window.
private final class WritingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class WritingBar {
    enum Action: Equatable { case word, all, dismiss }
    enum Mode: Equatable {
        case completion
        case suggestion(String)
        case listening
        case thinking
        case notice(symbol: String, message: String, tone: OverlayTone)
    }

    private let panel = WritingPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false
    )
    let view = WritingBarView(frame: .zero)
    var level: (() -> Float)?
    private var ticker: Task<Void, Never>?
    var isVisible: Bool { panel.isVisible }

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = view
    }

    nonisolated static func frame(size: CGSize, visible: CGRect, avoiding caret: CGPoint) -> CGRect {
        let width = min(size.width, visible.width)
        var frame = CGRect(x: (visible.midX - width / 2).rounded(), y: visible.minY + 18,
                           width: width, height: size.height)
        // A terminal's active line is often exactly where the bar would land.
        if frame.insetBy(dx: -24, dy: -22).contains(caret) {
            frame.origin.y = min(visible.maxY - size.height, caret.y + 32)
        }
        return frame
    }

    func show(_ mode: Mode, at anchor: CGPoint, onAction: @escaping (Action) -> Void) {
        guard let screen = NotchGeometry.screen(forTopLeftAnchor: anchor),
              let primary = NSScreen.screens.first else { hide(); return }
        let point = CGPoint(x: anchor.x, y: primary.frame.height - anchor.y)
        let keepListening = mode == .listening && view.mode == .listening && ticker != nil
        view.configure(mode, onAction: onAction)
        let rect = Self.frame(size: view.fittingSize, visible: screen.visibleFrame, avoiding: point)
        if panel.frame != rect { panel.setFrame(rect, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        guard !keepListening else { return }
        ticker?.cancel()
        ticker = nil
        if mode == .listening {
            view.resetMeter()
            let start = ContinuousClock.now
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    guard self != nil else { return }
                    self?.view.updateMeter(level: self?.level?() ?? 0,
                                           seconds: Int((ContinuousClock.now - start).components.seconds))
                    try? await Task.sleep(for: .milliseconds(66))
                }
            }
        }
    }

    func hide() {
        ticker?.cancel()
        ticker = nil
        view.onAction = nil
        if panel.isVisible { panel.orderOut(nil) }
    }
}

private final class BarButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    let command: WritingBar.Action
    var invoke: ((WritingBar.Action) -> Void)?

    init(_ command: WritingBar.Action, label: String) {
        self.command = command
        super.init(frame: .zero)
        title = ""
        isBordered = false
        focusRingType = .none
        setAccessibilityLabel(label)
        toolTip = label
        target = self
        action = #selector(performAction)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func performAction() { invoke?(command) }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            NSColor.white.withAlphaComponent(0.15).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 4), xRadius: 9, yRadius: 9).fill()
        }
        if command == .dismiss {
            NSColor(white: 0.85, alpha: 1).setStroke()
            let cross = NSBezierPath()
            cross.lineWidth = 1.5
            cross.lineCapStyle = .round
            for sign in [-1.0, 1.0] {
                cross.move(to: CGPoint(x: bounds.midX - 4, y: bounds.midY - 4 * sign))
                cross.line(to: CGPoint(x: bounds.midX + 4, y: bounds.midY + 4 * sign))
            }
            cross.stroke()
            return
        }
        let single = command == .word
        let key = CGRect(x: 5, y: bounds.midY - 10, width: single ? 32 : 46, height: 20)
        let shape = NSBezierPath(roundedRect: key, xRadius: 5, yRadius: 5)
        NSColor.white.withAlphaComponent(0.1).setFill()
        shape.fill()
        shape.lineWidth = 0.75
        NSColor.white.withAlphaComponent(0.22).setStroke()
        shape.stroke()
        WritingBarView.drawLabel(single ? "Tab" : "⇧ Tab", in: key, size: 11.5)
        WritingBarView.drawLabel(single ? "Word" : "All", in: CGRect(
            x: key.maxX + 6, y: 0, width: single ? 33 : 17, height: bounds.height
        ), size: 13)
    }
}

final class WritingBarView: NSView {
    private(set) var mode: WritingBar.Mode = .completion
    var onAction: ((WritingBar.Action) -> Void)?
    private let word = BarButton(.word, label: "Accept next word (Tab)")
    private let all = BarButton(.all, label: "Accept all (Shift + Tab)")
    private let close = BarButton(.dismiss, label: "Dismiss (Escape)")
    private(set) var samples = [CGFloat](repeating: 0, count: 9)
    private(set) var elapsed = "0:00"
    private static let rose = NSColor(srgbRed: 1, green: 0.44, blue: 0.6, alpha: 1)
    override var isFlipped: Bool { true }
    private static let suggestionFont = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let suggestionAttributes: [NSAttributedString.Key: Any] = [
        .font: suggestionFont, .foregroundColor: NSColor.white
    ]
    private static let measureOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    // A short offer fits beside the shortcuts. Give longer phrases their
    // own row so the writer can see the entire offer before accepting it.
    override var fittingSize: NSSize {
        let w: CGFloat
        switch mode {
        case .completion: w = 256
        case .suggestion(let text):
            let string = text as NSString
            let width = ceil(string.size(withAttributes: Self.suggestionAttributes).width)
            if width <= 260 && !text.contains(where: \.isNewline) {
                w = 276 + width
            } else {
                let textWidth = min(408, max(266, width))
                let measured = string.boundingRect(
                    with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                    options: Self.measureOptions, attributes: Self.suggestionAttributes
                )
                return NSSize(width: textWidth + 62, height: 58 + ceil(measured.height))
            }
        case .listening: w = 176
        case .thinking: w = 192
        case .notice(_, let message, _):
            let width = (message as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
            w = min(540, max(106, ceil(width) + 60))
        }
        return NSSize(width: w, height: 42)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = NSAppearance(named: .darkAqua)
        for button in [word, all, close] {
            button.invoke = { [weak self] command in self?.onAction?(command) }
            addSubview(button)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ mode: WritingBar.Mode, onAction: @escaping (WritingBar.Action) -> Void) {
        self.mode = mode
        self.onAction = onAction
        word.isHidden = true
        close.isHidden = false
        let label: String
        switch mode {
        case .completion:
            label = "Autocomplete"
            word.isHidden = false
        case .suggestion(let text):
            label = "Autocomplete, " + text
            word.isHidden = false
        case .thinking: label = "Finding words"
        case .listening: label = "Listening"
        case .notice(_, let message, _): label = message; close.isHidden = true
        }
        all.isHidden = word.isHidden
        close.setAccessibilityLabel(mode == .listening ? "Cancel dictation" : "Dismiss")
        setAccessibilityLabel(label)
        needsLayout = true
        needsDisplay = true
    }

    func resetMeter() {
        samples = Array(repeating: 0, count: 9)
        elapsed = "0:00"
    }

    func updateMeter(level: Float, seconds: Int) {
        samples.removeFirst()
        samples.append(CGFloat(level.isFinite ? min(1, max(0, level)) : 0))
        elapsed = String(format: "%d:%02d", seconds / 60, seconds % 60)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let row = bounds.height - 42
        word.frame = NSRect(x: bounds.width - 217, y: row + 3, width: 82, height: 36)
        all.frame = NSRect(x: bounds.width - 119, y: row + 3, width: 79, height: 36)
        close.frame = NSRect(x: bounds.width - 35, y: row + 4, width: 30, height: 34)
    }

    fileprivate static func drawLabel(_ text: String, in rect: CGRect, size: CGFloat, mono: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let font: NSFont = mono ? .monospacedDigitSystemFont(ofSize: size, weight: .medium)
                                : .systemFont(ofSize: size, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: style]
        let height = (text as NSString).size(withAttributes: attrs).height
        (text as NSString).draw(in: CGRect(x: rect.minX, y: (rect.midY - height / 2).rounded(),
                                          width: rect.width, height: ceil(height)), withAttributes: attrs)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 21, yRadius: 21)
        NSGradient(starting: NSColor(srgbRed: 0.144, green: 0.155, blue: 0.217, alpha: 1),
                   ending: NSColor(srgbRed: 0.07, green: 0.08, blue: 0.11, alpha: 1))?.draw(in: path, angle: 73)
        NSColor.white.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.7 : 0.2).setStroke()
        path.stroke()
        func divider(_ x: CGFloat) {
            NSColor.white.withAlphaComponent(0.22).setFill()
            NSRect(x: x, y: bounds.height - 29, width: 1, height: 16).fill()
        }
        func symbol(_ name: String, _ color: NSColor) {
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [color])) else { return }
            let scale = min(17 / max(1, image.size.width), 16 / max(1, image.size.height))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: 23.5 - size.width / 2, y: 21 - size.height / 2,
                                  width: size.width, height: size.height))
        }
        switch mode {
        case .completion, .suggestion:
            symbol("character.cursor.ibeam", NSColor(srgbRed: 0.77, green: 0.75, blue: 1, alpha: 1))
            if case .suggestion(let text) = mode {
                if bounds.height > 42 {
                    (text as NSString).draw(
                        with: CGRect(x: 40, y: 12, width: bounds.width - 62, height: bounds.height - 54),
                        options: Self.measureOptions, attributes: Self.suggestionAttributes
                    )
                } else {
                    Self.drawLabel(text, in: CGRect(x: 40, y: 0, width: bounds.width - 273, height: 42), size: 14)
                    divider(bounds.width - 222)
                }
            }
            divider(bounds.width - 128)
            divider(bounds.width - 38)
        case .listening:
            Self.rose.setFill()
            NSBezierPath(ovalIn: NSRect(x: 15, y: 17, width: 8, height: 8)).fill()
            for (i, sample) in samples.enumerated() {
                let h = 4 + sample * 18
                NSBezierPath(roundedRect: NSRect(x: 34 + CGFloat(i) * 6, y: 21 - h / 2, width: 3, height: h),
                             xRadius: 1.5, yRadius: 1.5).fill()
            }
            Self.drawLabel(elapsed, in: NSRect(x: 89, y: 0, width: 45, height: 42), size: 12.5, mono: true)
            divider(137)
        case .thinking:
            symbol("ellipsis", .systemIndigo)
            Self.drawLabel("Finding words…", in: NSRect(x: 35, y: 0, width: 118, height: 42), size: 13)
        case .notice(let name, let message, let tone):
            symbol(name, tone == .neutral ? .white : tone.color)
            Self.drawLabel(message, in: NSRect(x: 40, y: 0, width: bounds.width - 55, height: 42), size: 13)
        }
    }
}
