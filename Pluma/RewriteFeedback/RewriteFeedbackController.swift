import AppKit

enum RewriteUndoResult: Equatable, Sendable {
    case restored
    case contentChanged
    case unavailable

    var message: String {
        switch self {
        case .restored: "Original restored"
        case .contentChanged: "Text changed after the rewrite, so Undo was not applied"
        case .unavailable: "Undo is unavailable in this field"
        }
    }

}

private final class RewriteFeedbackPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }
}

private final class ClosureButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var handler: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(invokeHandler)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func invokeHandler() {
        handler?()
    }
}

enum RewritePreviewKey: Equatable, Sendable {
    case replace, keep, pass, cancelAndPass

    static func action(keyCode: Int64, flags: CGEventFlags, repeated: Bool) -> Self {
        guard flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn])
        else { return .pass }
        guard !repeated else { return .cancelAndPass }
        switch keyCode {
        case 36: return .replace
        case 53: return .keep
        default: return .cancelAndPass
        }
    }
}

// Installed for the selected editor's PID only. Keep AppKit, AX calls and
// actor hops out of this callback. The main queue drains the signal later.
private func rewriteKeyTap(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let forward = Unmanaged.passUnretained(event)
    guard let context else { return forward }
    let keys = Unmanaged<RewriteKeyMonitor>.fromOpaque(context).takeUnretainedValue()
    guard type == .keyDown else {
        keys.signal.or(data: 2)
        return forward
    }
    guard !SyntheticEventMarker.isPlumaEvent(event) else { return forward }
    let action = RewritePreviewKey.action(
        keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags,
        repeated: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    )
    switch action {
    case .pass: return forward
    case .cancelAndPass: keys.signal.or(data: 2); return forward
    case .keep: keys.signal.or(data: 2); return nil
    case .replace: keys.signal.or(data: 1); return nil
    }
}

private final class RewriteKeyMonitor: @unchecked Sendable {
    let signal = DispatchSource.makeUserDataOrSource(queue: .main)
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    @MainActor
    init?(pid: pid_t, decide: @escaping @MainActor @Sendable (Bool) -> Void) {
        signal.setEventHandler { [weak self] in
            guard let self else { return }
            let replace = signal.data == 1
            Task { @MainActor in decide(replace) }
        }
        signal.resume()
        guard pid > 0, let port = CGEvent.tapCreateForPid(
            pid: pid, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: rewriteKeyTap,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else { return nil }
        self.tap = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    deinit {
        signal.cancel()
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }
}

private class RewriteCard: NSView {
    static let graphite = NSColor(srgbRed: 27/255, green: 30/255, blue: 42/255, alpha: 1)
    static let blue = NSColor(srgbRed: 153/255, green: 204/255, blue: 1, alpha: 1)
    static let muted = NSColor(white: 0.86, alpha: 1)

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        Self.graphite.setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.15).setStroke()
        path.stroke()
    }

    func label(_ text: String, frame: CGRect, size: CGFloat, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.frame = frame
        label.font = .systemFont(ofSize: size)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        addSubview(label)
        return label
    }

    func icon(_ name: String, frame: CGRect, color: NSColor) {
        let icon = NSImageView(frame: frame)
        icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = color
        addSubview(icon)
    }

    @discardableResult
    func button(_ title: String, frame: CGRect, primary: Bool = false, action: @escaping () -> Void) -> ClosureButton {
        let button = ClosureButton(frame: frame)
        button.isBordered = false
        button.title = title
        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        button.font = font
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: font, .foregroundColor: primary ? Self.graphite : Self.muted
        ])
        if primary {
            button.wantsLayer = true
            button.layer?.cornerRadius = frame.height / 2
            button.layer?.backgroundColor = NSColor.white.cgColor
        }
        button.handler = action
        addSubview(button)
        return button
    }
}

private final class RewritePreviewView: RewriteCard {
    init(original: String, revised: String, pipeline: String, shortcuts: Bool, copyOnly: Bool,
         decide: @escaping (Bool) -> Void) {
        let width: CGFloat = revised.count > 80 || revised.contains("\n") ? 388 : 285
        let body = NSTextField(wrappingLabelWithString: revised)
        body.font = .systemFont(ofSize: 16)
        body.textColor = .white
        body.maximumNumberOfLines = 0
        body.lineBreakMode = .byWordWrapping
        let textWidth = width - 30
        let size = body.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude))
        let height = max(20, ceil(size?.height ?? 20))
        let visibleHeight = min(height, 190)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: visibleHeight + 93))
        appearance = NSAppearance(named: .darkAqua)
        icon("pencil.line", frame: CGRect(x: 16, y: 15, width: 15, height: 15), color: Self.blue)
        let before = original.split(whereSeparator: { $0.isWhitespace }).count
        let after = revised.split(whereSeparator: { $0.isWhitespace }).count
        let words = "\(before) → \(after) " + (after == 1 ? "word" : "words")
        let counts = label(words, frame: .zero, size: 12, color: Self.muted)
        // Leave room for accessibility font weight changes after the panel
        // adopts its effective appearance.
        let countsWidth = ceil(counts.intrinsicContentSize.width) + 24
        counts.alignment = .right
        counts.frame = CGRect(x: width - 14 - countsWidth, y: 14, width: countsWidth, height: 17)
        _ = label(pipeline, frame: CGRect(x: 36, y: 14, width: width - countsWidth - 60, height: 17),
                  size: 12, color: Self.blue)
        body.frame = CGRect(x: 13, y: 42, width: textWidth, height: height)
        if height > visibleHeight {
            let scroll = NSScrollView(frame: CGRect(x: 13, y: 42, width: textWidth, height: visibleHeight))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            body.setFrameOrigin(.zero)
            scroll.documentView = body
            addSubview(scroll)
            body.scroll(.zero)
        } else {
            addSubview(body)
        }
        let footerY = visibleHeight + 54
        let keep = button("Keep original", frame: CGRect(x: width - 201, y: footerY, width: 94, height: 26)) {
            decide(false)
        }
        keep.toolTip = shortcuts ? "Keep original (Esc)" : "Keep original"
        let verb = copyOnly ? "Copy" : "Replace"
        let apply = button(shortcuts ? verb + " ↵" : verb,
                           frame: CGRect(x: width - 97, y: footerY, width: 82, height: 26), primary: true) {
            decide(true)
        }
        apply.setAccessibilityLabel(copyOnly ? "Copy rewrite" : "Replace selection")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class RewriteSuccessView: RewriteCard {
    init(onUndo: @escaping @MainActor () async -> RewriteUndoResult, onDismiss: @escaping () -> Void) {
        super.init(frame: CGRect(x: 0, y: 0, width: 290, height: 50))
        icon("checkmark.circle.fill", frame: CGRect(x: 14, y: 16, width: 18, height: 18), color: .systemMint)
        let status = label("Selection updated", frame: CGRect(x: 38, y: 15, width: 148, height: 20),
                           size: 13, color: .white)
        let undo = button("Undo", frame: CGRect(x: 186, y: 12, width: 62, height: 26), primary: true) {}
        let done = button("✕", frame: CGRect(x: 251, y: 12, width: 30, height: 26), action: onDismiss)
        done.setAccessibilityLabel("Dismiss")
        undo.handler = { [weak undo, weak done] in
            undo?.isEnabled = false
            done?.isEnabled = false
            Task { @MainActor in
                let result = await onUndo()
                if result == .restored {
                    onDismiss()
                } else {
                    status.stringValue = result == .contentChanged ? "Text changed" : "Undo unavailable"
                    status.toolTip = result.message
                    status.textColor = .systemOrange
                    done?.isEnabled = true
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class RewriteFeedbackView: NSView {
    private let onDismiss: () -> Void

    init(
        original: String,
        revised: String,
        pipeline: String,
        destination: String,
        pasteHint: Bool,
        onUndo: @escaping @MainActor () async -> RewriteUndoResult,
        onDismiss: @escaping () -> Void
    ) {
        self.onDismiss = onDismiss
        super.init(frame: .zero)

        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = RewriteCard.graphite.cgColor
        layer?.cornerRadius = 18
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        let segments = WordDiffer.diff(original: original, revised: revised)
        let changes = WordDiffer.changeCount(segments)

        let title = NSTextField(labelWithString: "What changed")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .labelColor

        let closeButton = ClosureButton(frame: .zero)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = "Dismiss"
        closeButton.handler = onDismiss

        let heading = NSStackView(views: [title, NSView(), closeButton])
        heading.orientation = .horizontal
        heading.alignment = .centerY
        heading.spacing = 8

        let recipe = NSTextField(labelWithString: pipeline)
        recipe.font = .systemFont(ofSize: 11, weight: .medium)
        recipe.textColor = RewriteCard.blue
        recipe.lineBreakMode = .byTruncatingTail

        let changeWord = changes == 1 ? "change" : "changes"
        let status = NSTextField(labelWithString: "\(changes) \(changeWord) · \(destination)")
        status.font = .systemFont(ofSize: 11, weight: .semibold)
        status.textColor = .systemGreen

        let diff = NSTextField(wrappingLabelWithString: "")
        diff.attributedStringValue = Self.attributedDiff(segments)
        diff.maximumNumberOfLines = 5
        diff.lineBreakMode = .byTruncatingTail
        diff.preferredMaxLayoutWidth = 376
        diff.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let undoButton = ClosureButton(frame: .zero)
        undoButton.title = "Undo"
        undoButton.bezelStyle = .rounded
        undoButton.controlSize = .small

        let doneButton = ClosureButton(frame: .zero)
        doneButton.title = "Done"
        doneButton.bezelStyle = .rounded
        doneButton.controlSize = .small
        doneButton.keyEquivalent = "\r"
        doneButton.handler = onDismiss

        let hint = NSTextField(labelWithString: pasteHint ? "⌘V to paste" : "")
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = .tertiaryLabelColor

        let footer = NSStackView(views: [hint, NSView(), undoButton, doneButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8

        let content = NSStackView(views: [heading, recipe, status, diff, footer])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 9
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        heading.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        diff.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 408),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            heading.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32),
            footer.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32),
            diff.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32)
        ])

        undoButton.handler = { [weak undoButton, weak doneButton] in
            undoButton?.isEnabled = false
            doneButton?.isEnabled = false
            Task { @MainActor in
                let result = await onUndo()
                if result == .restored {
                    onDismiss()
                } else {
                    status.stringValue = result.message
                    status.textColor = .systemOrange
                    doneButton?.isEnabled = true
                }
            }
        }

        applyDynamicColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyDynamicColors()
    }

    private func applyDynamicColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.65).cgColor
        }
    }

    private static func attributedDiff(_ segments: [DiffSegment]) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let maximumDisplayedSegments = 180
        var displayed = Array(segments.prefix(maximumDisplayedSegments))
        if displayed.count < segments.count {
            displayed.append(DiffSegment(kind: .unchanged, text: "…"))
        }
        for (index, segment) in displayed.enumerated() {
            let text = segment.text + (index == displayed.count - 1 ? "" : " ")
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.labelColor
            ]
            switch segment.kind {
            case .unchanged:
                break
            case .removed:
                attributes[.foregroundColor] = NSColor.systemRed
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            case .added:
                attributes[.foregroundColor] = NSColor.systemGreen
                attributes[.font] = NSFont.systemFont(ofSize: 12, weight: .medium)
            }
            output.append(NSAttributedString(string: text, attributes: attributes))
        }
        return output
    }
}

/// The preview and its result share one nonactivating panel. Clipboard rewrites
/// already have an explicit copy trigger and go straight to the result.
@MainActor
final class RewriteFeedbackController {
    private let panel = RewriteFeedbackPanel()
    private var dismissTask: Task<Void, Never>?
    private var undoAction: (id: UUID, run: @MainActor () async -> RewriteUndoResult)?

    private struct Preview {
        let id: UUID
        let isCurrent: @MainActor () -> Bool
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var preview: Preview?
    private var keys: RewriteKeyMonitor?

    // Screen and selection below use AppKit's global bottom-left coordinates.
    nonisolated static func frame(for size: CGSize, selection: CGRect, visible: CGRect) -> CGRect {
        let safe = visible.insetBy(dx: 8, dy: 8)
        let below = selection.minY - size.height - 12
        let above = selection.maxY + 12
        let preferAbove = below < safe.minY && safe.maxY - selection.maxY > selection.minY - safe.minY
        return CGRect(
            x: max(safe.minX, min(selection.minX, safe.maxX - size.width)),
            y: max(safe.minY, min(preferAbove ? above : below, safe.maxY - size.height)),
            width: size.width, height: size.height
        ).integral
    }

    private func position(near selection: CGRect) {
        let point = CGPoint(x: selection.minX, y: selection.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let frame = Self.frame(for: panel.frame.size, selection: selection, visible: screen.visibleFrame)
        panel.setFrameOrigin(frame.origin)
    }

    func confirmSelection(
        original: String, revised: String, pipeline: String, selection: CGRect, pid: pid_t?,
        copyOnly: Bool = false, isCurrent: @escaping @MainActor () -> Bool,
        showPanel: (NSPanel) -> Void = { $0.orderFrontRegardless() }
    ) async -> Bool {
        dismiss()
        guard !Task.isCancelled, isCurrent() else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                preview = Preview(id: id, isCurrent: isCurrent, continuation: continuation)
                let decide: @MainActor @Sendable (Bool) -> Void = { [weak self] replace in
                    self?.finishPreview(id: id, replace: replace)
                }
                if let pid, AXIsProcessTrusted() {
                    keys = RewriteKeyMonitor(pid: pid, decide: decide)
                }
                let view = RewritePreviewView(
                    original: original, revised: revised, pipeline: pipeline,
                    shortcuts: keys != nil || pid == nil, copyOnly: copyOnly, decide: decide
                )
                let size = view.frame.size
                panel.contentView = view
                panel.setContentSize(size)
                position(near: selection)
                dismissTask = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                        guard let active = self?.preview, active.id == id else { return }
                        if !active.isCurrent() {
                            self?.finishPreview(id: id, replace: false)
                            return
                        }
                    }
                }
                showPanel(panel)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishPreview(id: id, replace: false) }
        }
    }

    private func finishPreview(id: UUID, replace: Bool) {
        guard let active = preview, active.id == id else { return }
        preview = nil
        dismiss()
        active.continuation.resume(returning: replace && active.isCurrent())
    }

    func showResult(
        original: String,
        revised: String,
        pipeline: String,
        destination: String,
        pasteHint: Bool,
        selection: CGRect? = nil,
        onUndo: @escaping @MainActor () async -> RewriteUndoResult,
        showPanel: (NSPanel) -> Void = { $0.orderFrontRegardless() }
    ) {
        dismiss()
        // AppKit can retain a dismissed view. Give the card a reference to
        // this action by ID so its Undo cannot outlive or target another edit.
        let id = UUID()
        undoAction = (id, onUndo)
        let undo: @MainActor () async -> RewriteUndoResult = { [weak self] in
            guard let action = self?.undoAction, action.id == id else { return .unavailable }
            return await action.run()
        }
        let close: () -> Void = { [weak self] in
            guard self?.undoAction?.id == id else { return }
            self?.dismiss()
        }
        if let selection {
            let view = RewriteSuccessView(onUndo: undo, onDismiss: close)
            let size = view.frame.size
            panel.contentView = view
            panel.setContentSize(size)
            position(near: selection)
        } else {
            let view = RewriteFeedbackView(
                original: original, revised: revised, pipeline: pipeline, destination: destination,
                pasteHint: pasteHint, onUndo: undo, onDismiss: close
            )
            panel.contentView = view
            view.layoutSubtreeIfNeeded()
            panel.setContentSize(view.fittingSize)
            positionTopRight()
        }
        showPanel(panel)

        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        keys = nil
        let pending = preview
        preview = nil
        pending?.continuation.resume(returning: false)
        dismissTask?.cancel()
        dismissTask = nil
        undoAction = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func positionTopRight() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(
            x: visible.maxX - panel.frame.width - 16,
            y: visible.maxY - panel.frame.height - 12
        ))
    }
}
