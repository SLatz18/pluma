import AppKit

// Pure-AppKit pill: the previous SwiftUI hosting view re-entered
// setNeedsUpdateConstraints during display-cycle layout and crashed the app
// (twice), so the overlay avoids a SwiftUI graph entirely.
//
// This is the chip the app wears when it is talking about itself — progress,
// errors, permission nags — and the fallback for the cases where ghost text
// cannot be drawn honestly. Text the user is about to accept goes to
// GhostTextView instead.
// Shaped after the completion chip macOS itself puts under the caret when it
// wants to fix a word: a capsule, a light fill, a soft shadow, the word in
// ordinary text colour, and a hairline before the trailing glyph. People have
// been dismissing that chip for years, so it needs no explaining.
//
// It departs from the system's in one place, deliberately. macOS puts an ✕
// there, because its chip applies itself unless you refuse. This one is offered
// rather than applied, so the trailing glyph is ⇥ — the key that takes it.
// Internal (not private) so the DEBUG component previews can render the same
// pill the live overlay uses; nothing outside this file constructs it in
// release builds.
final class OverlayPillRenderer: NSVisualEffectView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "⇥")
    private let divider = NSView()
    private let stack = NSStackView()

    // The system chip's own proportions: roomy sides, tight top and bottom.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = NSAppearance(named: .darkAqua)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        label.font = DS.roundedUIFont(ofSize: DS.Overlay.textSize)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.preferredMaxLayoutWidth = DS.Overlay.maximumTextWidth

        hintLabel.font = DS.roundedUIFont(ofSize: DS.Overlay.textSize - 1)
        hintLabel.textColor = .tertiaryLabelColor

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([divider.widthAnchor.constraint(equalToConstant: 1)])

        applyDynamicColors()

        iconView.contentTintColor = .secondaryLabelColor

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = DS.Overlay.itemSpacing
        stack.edgeInsets = NSEdgeInsets(
            top: DS.Overlay.verticalInset, left: DS.Overlay.horizontalInset,
            bottom: DS.Overlay.verticalInset, right: DS.Overlay.horizontalInset
        )
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(divider)
        stack.addArrangedSubview(hintLabel)

        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: DS.Overlay.height),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            // The hairline runs the text's height, not the capsule's, so it
            // stops short of the rounded ends.
            divider.heightAnchor.constraint(equalTo: label.heightAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // The design system's card radius, capped so a short pill still reads as
    // a capsule. At the standard height the two agree exactly, which is the
    // point: the chip at the caret shares its curvature with the cards in the
    // main window.
    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.height / 2, DS.Overlay.radius)
    }

    // CGColors are resolved snapshots: without this, a dark↔light switch while
    // the pill is up leaves the border and hairline painted for the old mode.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyDynamicColors()
    }

    private func applyDynamicColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
            divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
        }
    }

    // One size, one weight, one width, one colour for every pill the app shows.
    // Suggesting, dictating, and reporting a problem are different messages, but
    // they arrive in the same place wearing the same chip; a size that shifted
    // between them would read as three components rather than one.
    private func applySharedTypography(lineBreak: NSLineBreakMode = .byTruncatingTail) {
        label.font = DS.roundedUIFont(ofSize: DS.Overlay.textSize)
        label.textColor = .labelColor
        label.maximumNumberOfLines = 1
        label.lineBreakMode = lineBreak
        label.preferredMaxLayoutWidth = DS.Overlay.maximumTextWidth
        hintLabel.font = DS.roundedUIFont(ofSize: DS.Overlay.textSize - 1)
        iconView.image = iconView.image?.withSymbolConfiguration(
            .init(pointSize: DS.Overlay.textSize - 1, weight: .semibold)
        )
    }

    func showSuggestion(_ text: String) {
        RecordingPulse.stop(on: iconView)
        iconView.isHidden = true
        divider.isHidden = false
        hintLabel.isHidden = false
        applySharedTypography()
        // The accept hint wears autocomplete's own tint — the same indigo the
        // feature wears in the main window — softened so it stays a hint.
        hintLabel.textColor = DS.FeatureColor.autocomplete.nsColor.withAlphaComponent(0.75)
        label.stringValue = text
    }

    func showStatus(
        systemImage: String,
        message: String,
        tone: OverlayTone,
        pulses: Bool
    ) {
        iconView.isHidden = false
        iconView.contentTintColor = tone.color
        iconView.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: DS.Overlay.textSize - 1, weight: .semibold))
        if pulses {
            RecordingPulse.start(on: iconView)
        } else {
            RecordingPulse.stop(on: iconView)
        }
        divider.isHidden = true
        hintLabel.isHidden = true
        applySharedTypography()
        label.stringValue = message
    }

    func showDictation(transcript: String) {
        iconView.isHidden = false
        // Dictation's feature tint, not alarm red: the pulse already says
        // "live", so the colour is free to say whose pill this is.
        iconView.contentTintColor = DS.FeatureColor.dictation.nsColor
        iconView.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Recording")?
            .withSymbolConfiguration(.init(pointSize: DS.Overlay.textSize - 1, weight: .semibold))
        RecordingPulse.start(on: iconView)
        divider.isHidden = true
        hintLabel.isHidden = true
        // Volatile results get revised as more audio arrives, so keep the tail —
        // the newest words — visible rather than the beginning.
        applySharedTypography(lineBreak: transcript.isEmpty ? .byTruncatingTail : .byTruncatingHead)
        label.textColor = transcript.isEmpty ? .secondaryLabelColor : .labelColor
        label.stringValue = transcript.isEmpty ? "Listening…" : transcript
    }
}

// The notch HUD: a Liquid Glass capsule that descends out from under the
// notch when pluma has something to say about itself — "Rewriting 2 of 3…",
// "Listening", a permission wall — and retracts when it is done. On a display
// without a notch the same capsule hangs from the top centre of the screen.
//
// The glass is one uniformly rounded shape. Its top corners are hidden above
// the screen edge (the panel's frame extends past the top by
// DS.Overlay.notchHeadroom), so the visible part is flush with the notch and
// only the bottom corners show. Nothing here pretends to be the document, so
// unlike ghost text it is free to look like a piece of the system.
//
// Pure AppKit for the same reason the pill is: the overlay must stay outside
// SwiftUI's display cycle.
final class NotchHUDRenderer: NSView {
    private let glass = NSGlassEffectView()
    private let body = NSView()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private var stackTop: NSLayoutConstraint?
    private var hiddenTopHeight: CGFloat = 0
    private var minimumWidth: CGFloat = 0
    private(set) var isFlushWithScreenTop = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        // Sized before it is handed over so the stack's constraints have a real
        // reference even if the glass view keeps the content view's own frame.
        body.frame = glass.bounds
        body.autoresizingMask = [.width, .height]
        glass.contentView = body

        label.font = DS.roundedUIFont(ofSize: DS.Overlay.textSize, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.preferredMaxLayoutWidth = DS.Overlay.maximumTextWidth
        label.alignment = .center

        iconView.contentTintColor = .secondaryLabelColor

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = DS.Overlay.itemSpacing
        stack.edgeInsets = NSEdgeInsets(
            top: 0, left: DS.Overlay.horizontalInset + DS.Spacing.xSmall,
            bottom: 0, right: DS.Overlay.horizontalInset + DS.Spacing.xSmall
        )
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(stack)

        let top = stack.topAnchor.constraint(
            equalTo: body.topAnchor, constant: DS.Overlay.notchTopInset
        )
        stackTop = top
        NSLayoutConstraint.activate([
            top,
            stack.bottomAnchor.constraint(
                equalTo: body.bottomAnchor, constant: -DS.Overlay.notchBottomInset
            ),
            stack.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: body.leadingAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Which display the HUD hangs from decides how much of it is hidden (the
    // headroom plus the notch) and how wide it must be to clear the notch.
    func configure(for display: NotchGeometry.Display) {
        isFlushWithScreenTop = display.notch != nil
        hiddenTopHeight = NotchGeometry.hiddenTopHeight(for: display)
        minimumWidth = NotchGeometry.minimumWidth(for: display)
        stackTop?.constant = hiddenTopHeight + DS.Overlay.notchTopInset
        needsLayout = true
    }

    // The message plus the part of the shape nobody sees. The controller sizes
    // the panel from this, so it has to include the offscreen headroom.
    override var fittingSize: NSSize {
        let inner = stack.fittingSize
        let width = max(inner.width, minimumWidth)
        let height = hiddenTopHeight + DS.Overlay.notchTopInset + inner.height
            + DS.Overlay.notchBottomInset
        return NSSize(width: ceil(width), height: ceil(height))
    }

    // Flush with the screen the shape keeps the notch radius on its bottom
    // corners; hanging free under a menu bar it becomes a capsule.
    override func layout() {
        super.layout()
        glass.cornerRadius = isFlushWithScreenTop
            ? DS.Overlay.notchRadius
            : min(bounds.height / 2, DS.Overlay.notchRadius)
    }

    func showStatus(
        systemImage: String,
        message: String,
        tone: OverlayTone,
        pulses: Bool
    ) {
        iconView.contentTintColor = tone.color
        iconView.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: DS.Overlay.textSize, weight: .semibold))
        iconView.isHidden = iconView.image == nil
        if pulses {
            RecordingPulse.start(on: iconView)
        } else {
            RecordingPulse.stop(on: iconView)
        }
        label.stringValue = message
        // Alarm tones wash the glass faintly in their colour; progress and
        // neutral notices leave it clear so the tint means something.
        switch tone {
        case .neutral, .accent:
            glass.tintColor = nil
        case .recording, .warning, .failure:
            glass.tintColor = tone.color.withAlphaComponent(0.18)
        }
        needsLayout = true
    }
}

// The one panel behind every overlay. The notch HUD's frame deliberately
// extends past the top edge of the screen; AppKit's default would pull it back
// inside and expose the glass's top corners.
private final class OverlayPanel: NSPanel {
    var allowsFrameAboveScreen = false

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        allowsFrameAboveScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

@MainActor
final class SuggestionOverlayController {
    // One panel is shared by autocomplete, selection rewrite, dictation, and
    // reader. Shows always preempt (last writer wins), but a hide only lands if the
    // current presentation belongs to the caller — so a delayed hide (e.g. a
    // status flash's 2.5 s timer) can't kill a newer presentation.
    enum Owner {
        case autocomplete, rewrite, dictation, reader, developer
    }

    // Set only while developer-mode caret tracing is on, so the trace panel can
    // draw where the ghost text actually landed next to where the caret was
    // reported. Nil in every normal run — one optional check per present.
    // Weak: the developer-mode object owns the panel, not the overlay.
    weak var ghostTrace: (any GhostTracing)?

    private enum Placement {
        case topLeft(CGPoint)
        case ghost(CaretGeometry)
        case notch(NotchGeometry.Display)
    }

    private var panel: OverlayPanel?
    private var pill: OverlayPillRenderer?
    private var ghost: GhostTextView?
    private var notchHUD: NotchHUDRenderer?
    private var pendingContent: NSView?
    private var pendingPlacement: Placement?
    private var currentOwner: Owner?
    private var animatesNextFrameChange = false
    private var lastPillTopLeftAnchor: CGPoint?
    // Bumped by every show and every hide so a fade-out's deferred orderOut
    // can never kill a presentation that arrived after the hide started.
    private var hideGeneration = 0

    private lazy var bar = WritingBar()
    private(set) var barMode: WritingBar.Mode?
    var onCompletionAction: ((WritingBar.Action) -> Void)?
    var onCancelListening: (() -> Void)?
    var microphoneLevel: (() -> Float)?
    var isVisible: Bool { panel?.isVisible == true || bar.isVisible }

    // A show and a hide can land in one event-loop turn. The generation
    // check keeps either window from returning after the offer was cancelled.
    private func presentBar(_ mode: WritingBar.Mode?, at point: CGPoint?) {
        barMode = mode
        let generation = hideGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, hideGeneration == generation else { return }
            guard let mode, let point else { bar.hide(); return }
            bar.level = microphoneLevel
            bar.show(mode, at: point) { [weak self] action in
                guard let self, self.barMode == mode, self.hideGeneration == generation else { return }
                switch mode {
                case .listening: self.onCancelListening?()
                case .completion, .suggestion, .thinking: self.onCompletionAction?(action)
                case .notice: break
                }
            }
        }
    }

    private func retireTextWindow() {
        pendingContent = nil
        pendingPlacement = nil
        hideGeneration += 1
        let generation = hideGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, hideGeneration == generation else { return }
            panel?.orderOut(nil)
        }
    }

    func showThinking(at anchor: CGPoint) {
        guard currentOwner == nil else { return }
        currentOwner = .autocomplete
        retireTextWindow()
        presentBar(.thinking, at: anchor)
    }

    // The preview lives in its own panel. Hide the progress UI but retain
    // ownership so a terminal redraw cannot start an autocomplete request.
    func withRewritePreview(_ present: () async -> Bool) async -> Bool {
        guard currentOwner == .rewrite else { return false }
        retireTextWindow()
        presentBar(nil, at: nil)
        let generation = hideGeneration
        let confirmed = await present()
        guard currentOwner == .rewrite, hideGeneration == generation else { return false }
        currentOwner = nil
        return confirmed
    }

    func hideThinking() {
        if currentOwner == .autocomplete, barMode == .thinking { hide() }
    }

    // Who the pill currently belongs to, so the arbitration between an ambient
    // suggestion and a held-key recording can be tested without a screen.
    var owner: Owner? { currentOwner }

    var onAutocompleteInterrupted: (() -> Void)?
    var statusPlacement: () -> StatusPlacement = { Preferences.statusPlacement() }
    var companionRunning: () -> Bool = { NotchCompanions.isRunning }

    private var reduceMotion: Bool {
        DS.Motion.reduceMotion
    }

    // The last-resort anchor, and deliberately the only place the mouse is
    // used: it has no relationship to where text will land, so it is reserved
    // for messages that have no field to point at at all ("Click into a text
    // field first", "Rewrite needs Accessibility access").
    //
    // NSEvent.mouseLocation is Cocoa bottom-left-origin; AX/overlay coordinates
    // are top-left-origin on the primary display.
    static func mouseTopLeftPoint() -> CGPoint {
        let mouse = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? mouse.y
        return CGPoint(x: mouse.x + 8, y: primaryHeight - mouse.y + 12)
    }

    static func hasInlineRoom(at caret: CaretGeometry, field: CGRect?) -> Bool {
        let edge = screenMaxX(forCaretRect: caret.rect)
        return min(field?.maxX ?? edge, edge) - caret.rect.maxX >= 60 + GhostTextGeometry.trailingGap
    }

    func show(_ presentation: OverlayPresentation, from owner: Owner, withShortcuts: Bool = false) {
        // Autocomplete is the only ambient speaker here — it offers things
        // nobody asked for. Dictation, selection rewrite, reader, and the
        // developer trace all run because the writer is holding a key or pressed
        // one, so they take the pill and keep it. Without this the two simply raced:
        // hold the dictation shortcut and the next completion would land on top
        // of "Listening…", then the transcript would land on top of that.
        // Ownership decides this, not visibility: presentation is deferred a run
        // loop turn, so a completion arriving in the same turn as the recording
        // would find the panel still not visible and take it anyway.
        if owner == .autocomplete, let currentOwner, currentOwner != .autocomplete {
            return
        }
        let previousOwner = currentOwner
        currentOwner = owner
        if owner != .autocomplete, previousOwner != owner { onAutocompleteInterrupted?() }
        ensurePanel()
        guard let pill, let ghost else { return }
        let isPillHandover = previousOwner != nil
            && previousOwner != owner
            && panel?.isVisible == true
            && panel?.contentView === pill
        animatesNextFrameChange = false

        var mode: WritingBar.Mode?
        var barAnchor = presentation.anchor
        defer { presentBar(mode, at: barAnchor) }
        switch presentation.content {
        case let .ghost(text, caret, style, fieldFrame):
            if owner == .autocomplete { mode = .completion }
            if owner == .dictation { mode = .listening }
            barAnchor = CGPoint(x: caret.rect.maxX, y: caret.rect.midY)
            lastPillTopLeftAnchor = nil
            let font = Self.ghostFont(for: caret)
            let budget = GhostTextGeometry.widthBudget(
                caretMaxX: caret.rect.maxX,
                fieldMaxX: fieldFrame?.maxX,
                screenMaxX: Self.screenMaxX(forCaretRect: caret.rect)
            )
            DebugLog.log(
                "ghost \(style) at \(FocusedFieldTracker.describe(caret.rect)) "
                    + "via \(caret.source.title), font \(font.fontName) "
                    + "\(Int(font.pointSize))pt (\(caret.font == nil ? "inferred" : "reported")), "
                    + "budget \(Int(budget))pt",
                at: .verbose
            )
            ghost.show(text: text, style: style, font: font, maxWidth: budget)
            present(ghost, placement: .ghost(caret))

        case let .suggestion(text):
            guard let anchor = presentation.anchor else { return }
            if withShortcuts && owner == .autocomplete {
                mode = .suggestion(text.trimmingCharacters(in: .whitespacesAndNewlines))
                lastPillTopLeftAnchor = nil
                retireTextWindow()
                return
            }
            pill.showSuggestion(text)
            animatesNextFrameChange = isPillHandover
            present(
                pill,
                placement: .topLeft(stabilizedPillAnchor(anchor, preserveVertical: isPillHandover))
            )

        case let .dictation(transcript):
            guard let anchor = presentation.anchor else { return }
            if owner == .dictation {
                mode = .listening
                if transcript.isEmpty { retireTextWindow(); return }
            }
            pill.showDictation(transcript: transcript)
            animatesNextFrameChange = isPillHandover
            present(
                pill,
                placement: .topLeft(stabilizedPillAnchor(anchor, preserveVertical: isPillHandover))
            )

        case let .status(systemImage, message, tone, pulses):
            guard let anchor = presentation.anchor else { return }
            if statusPlacement() == .bottom {
                mode = .notice(symbol: systemImage, message: message, tone: tone)
                lastPillTopLeftAnchor = nil
                retireTextWindow()
                return
            }
            // Status is the app talking about itself, so it may leave the
            // caret for the notch. The anchor still picks the display: a
            // notice about a field on the external monitor hangs from that
            // monitor's top edge, not the laptop's notch.
            if let notchHUD,
               OverlayPlacementPolicy.usesNotch(
                   for: presentation.content,
                   placement: statusPlacement(),
                   companionRunning: companionRunning()
               ),
               let screen = NotchGeometry.screen(forTopLeftAnchor: anchor)
            {
                lastPillTopLeftAnchor = nil
                notchHUD.showStatus(
                    systemImage: systemImage,
                    message: message,
                    tone: tone,
                    pulses: pulses
                )
                present(notchHUD, placement: .notch(NotchGeometry.display(for: screen)))
                return
            }
            pill.showStatus(
                systemImage: systemImage,
                message: message,
                tone: tone,
                pulses: pulses
            )
            animatesNextFrameChange = isPillHandover
            present(
                pill,
                placement: .topLeft(stabilizedPillAnchor(anchor, preserveVertical: isPillHandover))
            )
        }
    }

    // True while the notch HUD is the panel's content, visible or fading.
    var isShowingAtNotch: Bool {
        panel?.contentView === notchHUD && panel?.isVisible == true
    }

    // Forget the vertical smoothing baseline so the next pill anchors at its own
    // proposed point instead of easing toward the last one. The baseline is
    // otherwise only cleared on hide, but a terminating notice ("Nothing was
    // heard") lingers for DS.Motion.flash and an autocomplete suggestion can sit
    // there too — either keeps the panel visible across a caret move, and the
    // next session's first pill would inherit that stale line (as a jitter snap
    // within tolerance, or verbatim across an owner handover). A new session
    // calls this so "Listening…" lands where the caret actually is.
    func resetPillAnchorBaseline() {
        lastPillTopLeftAnchor = nil
    }

    private func stabilizedPillAnchor(
        _ proposed: CGPoint,
        preserveVertical: Bool
    ) -> CGPoint {
        guard
            panel?.isVisible == true,
            panel?.contentView === pill,
            let previous = lastPillTopLeftAnchor
        else {
            lastPillTopLeftAnchor = proposed
            return proposed
        }

        let resolved = CGPoint(
            x: proposed.x,
            y: Self.stabilizedPillY(
                proposed: proposed.y,
                previous: previous.y,
                preserveVertical: preserveVertical
            )
        )
        lastPillTopLeftAnchor = resolved
        return resolved
    }

    nonisolated static func stabilizedPillY(
        proposed: CGFloat,
        previous: CGFloat,
        preserveVertical: Bool
    ) -> CGFloat {
        if preserveVertical
            || abs(proposed - previous) <= DS.Overlay.verticalJitterTolerance
        {
            return previous
        }
        return proposed
    }

    // A status that dismisses itself — for permission nags, mis-presses, and
    // failures. The owner-scoped hide means a flash that fires just before a
    // newer presentation can't hide it.
    func flash(
        systemImage: String,
        message: String,
        tone: OverlayTone = .warning,
        atTopLeftPoint point: CGPoint,
        from owner: Owner
    ) {
        show(
            .status(systemImage: systemImage, message: message, tone: tone, anchor: point),
            from: owner
        )
        let generation = hideGeneration
        Task { [weak self] in
            try? await Task.sleep(for: DS.Motion.flash)
            guard self?.hideGeneration == generation else { return }
            self?.hide(from: owner)
        }
    }

    // Most flashes anchor at the pointer — the one place the writer is
    // guaranteed to be looking right after a hotkey press.
    func flashAtMouse(
        systemImage: String,
        message: String,
        tone: OverlayTone = .warning,
        from owner: Owner
    ) {
        flash(
            systemImage: systemImage, message: message, tone: tone,
            atTopLeftPoint: Self.mouseTopLeftPoint(), from: owner
        )
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let pill = OverlayPillRenderer(frame: .zero)
        let ghost = GhostTextView(frame: .zero)
        let notchHUD = NotchHUDRenderer(frame: .zero)
        let panel = OverlayPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [
            .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary
        ]
        panel.ignoresMouseEvents = true
        panel.contentView = pill
        self.panel = panel
        self.pill = pill
        self.ghost = ghost
        self.notchHUD = notchHUD
    }

    // Deferred one run loop turn so window mutations never land inside an
    // in-flight display cycle. What to draw is parked on the controller rather
    // than captured, both to keep the closure's captures to `self` alone and
    // because a show that arrives first is meant to lose to a later one.
    private func present(_ content: NSView, placement: Placement) {
        pendingContent = content
        pendingPlacement = placement
        hideGeneration += 1
        DispatchQueue.main.async { [weak self] in
            guard
                let self, let panel,
                let content = pendingContent,
                let placement = pendingPlacement
            else { return }
            let previousContent = panel.contentView
            if previousContent !== content {
                panel.contentView = content
            }
            if case let .notch(display) = placement {
                presentAtNotch(
                    content, display: display, panel: panel,
                    wasAlreadyAtNotch: panel.isVisible && previousContent === content
                )
                return
            }
            // Back from the notch: the chip and ghost text live among ordinary
            // windows, inside the screen.
            panel.level = .floating
            panel.allowsFrameAboveScreen = false
            // The chip is a thing sitting above the document and casts a shadow
            // like the system's own. Ghost text is pretending to be the document,
            // and a shadow would give it away instantly.
            panel.hasShadow = content === self.pill
            content.layoutSubtreeIfNeeded()
            let fitting = content.fittingSize

            // A handover animates its whole frame, so the size must not be
            // applied up front — that is the change the writer is meant to see.
            // Only chip-to-chip counts: a frame gliding from the notch down to
            // the caret would read as the notice falling out of the screen.
            let handover = animatesNextFrameChange && panel.isVisible && !reduceMotion
                && previousContent === self.pill && content === self.pill
            animatesNextFrameChange = false
            if !handover {
                panel.setContentSize(fitting)
                // A second pass: the baseline offset below is only meaningful
                // once the label has been laid out at its final width.
                content.layoutSubtreeIfNeeded()
            }

            let target: CGPoint
            switch placement {
            case .notch:
                return // Already presented above, before caret-specific sizing.
            case let .topLeft(point):
                target = clampedOrigin(forTopLeftPoint: point, panelSize: fitting)
            case let .ghost(caret):
                let ghost = content as? GhostTextView
                let offset = ghost?.baselineOffsetFromTop ?? 0
                let caretBaseline = GhostTextGeometry.baselineY(
                    forCaretRect: caret.rect,
                    lineHeight: ghost?.lineHeight,
                    baselineOffset: offset
                )
                let topLeft = CGPoint(
                    x: caret.rect.maxX + GhostTextGeometry.caretGap
                        - (ghost?.textInsetFromLeading ?? 0),
                    y: caretBaseline - offset
                )
                target = ghostOrigin(forTopLeftPoint: topLeft, panelSize: fitting)
                ghostTrace?.show(caret: caret, ghostFrame: NSRect(origin: target, size: fitting))
            }

            // The suggestion giving way to the recording: one pill resizing in
            // place, rather than a blink out and a new one appearing.
            if handover {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = DS.Motion.present
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(
                        NSRect(origin: target, size: fitting), display: true
                    )
                }
                return
            }

            // Caret-tracking updates stay instant so the text never lags a
            // keystroke; only a fresh appearance earns the fade-and-rise.
            guard !panel.isVisible, !reduceMotion else {
                panel.alphaValue = 1
                panel.setFrameOrigin(target)
                panel.orderFrontRegardless()
                return
            }
            // Autocomplete's pill earns a small rise as it fades in — it is
            // arriving unbidden and the motion announces it. Dictation's does
            // not: the writer pressed a key and is looking straight at the
            // caret, so a 5pt lift reads as the pill drifting rather than
            // entering. Fade it in where it will stay.
            let rise = currentOwner == .dictation ? 0 : DS.Motion.rise
            panel.alphaValue = 0
            panel.setFrameOrigin(CGPoint(x: target.x, y: target.y - rise))
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DS.Motion.present
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrameOrigin(target)
            }
        }
    }

    // The HUD is sized from its own fitting size (message plus the hidden top),
    // framed by NotchGeometry, and shown above the menu bar. A fresh appearance
    // descends from behind the notch; a message replacing one already up glides
    // to its new width in place.
    private func presentAtNotch(
        _ content: NSView,
        display: NotchGeometry.Display,
        panel: OverlayPanel,
        wasAlreadyAtNotch: Bool
    ) {
        (content as? NotchHUDRenderer)?.configure(for: display)
        panel.level = .statusBar
        panel.allowsFrameAboveScreen = display.notch != nil
        // Flush with the notch the shape has no visible top edge to shadow; a
        // free-hanging capsule casts one like the chip does.
        panel.hasShadow = display.notch == nil
        content.layoutSubtreeIfNeeded()
        let fitting = content.fittingSize
        let target = NotchGeometry.panelFrame(for: display, size: fitting)
        DebugLog.log(
            "notch HUD \(display.notch == nil ? "island" : "flush") "
                + "\(Int(target.width))×\(Int(target.height)) at \(Int(target.minX)),\(Int(target.minY))",
            at: .verbose
        )

        if wasAlreadyAtNotch, !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DS.Motion.notchResize
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(target, display: true)
            }
            return
        }

        guard !reduceMotion else {
            panel.alphaValue = 1
            panel.setFrame(target, display: true)
            panel.orderFrontRegardless()
            return
        }

        panel.alphaValue = 0
        panel.setFrame(NotchGeometry.tuckedFrame(for: display, target: target), display: false)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.notchPresent
            // Fast out of the notch, soft landing — the same shape the system's
            // own notch animations have.
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    func hide() {
        let dismissCompletion = currentOwner == .autocomplete
        currentOwner = nil
        pendingContent = nil
        pendingPlacement = nil
        lastPillTopLeftAnchor = nil
        hideGeneration += 1
        let generation = hideGeneration
        presentBar(nil, at: nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.hideGeneration == generation, let panel, panel.isVisible else { return }
            // The bar orders out on this turn. Retire its inline text with it,
            // even if AppKit is still animating the initial presentation.
            if reduceMotion || (dismissCompletion && panel.contentView === ghost) {
                panel.orderOut(nil)
                return
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = DS.Motion.dismiss
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.hideGeneration == generation else { return }
                    self.panel?.orderOut(nil)
                    self.panel?.alphaValue = 1
                }
            })
        }
    }

    func hide(from owner: Owner) {
        guard currentOwner == owner else { return }
        hide()
    }

    // AX coordinates are top-left-origin relative to the primary display;
    // Cocoa window origins are bottom-left-origin on that same display. The
    // pill is kept fully inside the target screen's visible frame so a caret
    // at the screen edge never pushes it offscreen.
    private func clampedOrigin(forTopLeftPoint point: CGPoint, panelSize: NSSize) -> CGPoint {
        guard let primary = NSScreen.screens.first else { return point }
        let cocoaPoint = CGPoint(x: point.x, y: primary.frame.height - point.y)
        let origin = CGPoint(x: cocoaPoint.x, y: cocoaPoint.y - panelSize.height)

        let screen = NSScreen.screens.first { NSPointInRect(cocoaPoint, $0.frame) } ?? primary
        let visible = screen.visibleFrame.insetBy(
            dx: DS.Overlay.screenInset,
            dy: DS.Overlay.screenInset
        )
        return CGPoint(
            x: max(visible.minX, min(origin.x, max(visible.minX, visible.maxX - panelSize.width))),
            y: max(visible.minY, min(origin.y, max(visible.minY, visible.maxY - panelSize.height)))
        )
    }

    // Ghost text is clamped vertically but never horizontally: sliding it left
    // to keep it onscreen would park it in the middle of the user's sentence.
    // Overrun is prevented earlier instead, by the width budget the text was
    // truncated to.
    private func ghostOrigin(forTopLeftPoint point: CGPoint, panelSize: NSSize) -> CGPoint {
        guard let primary = NSScreen.screens.first else { return point }
        let cocoaPoint = CGPoint(x: point.x, y: primary.frame.height - point.y)
        let origin = CGPoint(x: cocoaPoint.x, y: cocoaPoint.y - panelSize.height)

        let screen = NSScreen.screens.first { NSPointInRect(cocoaPoint, $0.frame) } ?? primary
        let visible = screen.visibleFrame
        return CGPoint(
            x: origin.x,
            y: max(visible.minY, min(origin.y, max(visible.minY, visible.maxY - panelSize.height)))
        )
    }

    // Match the field's own typeface and size when Accessibility named them, so
    // the ghost text continues the sentence in the same hand it is written in.
    // Falling back to the system font at an inferred size is a visible tell:
    // Helvetica at 12 pt against San Francisco at 11 pt reads as a different
    // piece of text sitting nearby, which is exactly the illusion to avoid.
    private static func ghostFont(for caret: CaretGeometry) -> NSFont {
        let size = GhostTextGeometry.fontSize(
            forCaretHeight: caret.rect.height, reportedSize: caret.font?.size
        )
        if let name = caret.font?.name, let matched = NSFont(name: name, size: size) {
            return matched
        }
        return .systemFont(ofSize: size)
    }

    // The right edge of the display the caret is on, in AX coordinates. Only y
    // differs between the two systems, so x carries over untouched.
    private static func screenMaxX(forCaretRect rect: CGRect) -> CGFloat {
        guard let primary = NSScreen.screens.first else { return rect.maxX }
        let cocoaPoint = CGPoint(x: rect.midX, y: primary.frame.height - rect.midY)
        let screen = NSScreen.screens.first { NSPointInRect(cocoaPoint, $0.frame) } ?? primary
        return screen.visibleFrame.maxX
    }
}
