import AppKit

/// Walks the user through granting macOS permissions one at a time.
///
/// For each permission it (1) makes macOS list pluma so there is a switch to
/// flip, (2) opens exactly that pane in System Settings, and (3) floats a small
/// guide beside the Settings window that says what to click, offers pluma's
/// icon to drag into the list when pluma is missing, and notices the moment
/// the grant lands. Permissions macOS only applies to a fresh process get a
/// restart button instead.
///
/// The panel is pure AppKit, like the overlay: no SwiftUI hosting.
@MainActor
final class PermissionGuideController {
    static let shared = PermissionGuideController()

    private let center: PermissionCenter
    private let defaults: UserDefaults
    private var queue: [PermissionKind] = []
    private var current: PermissionKind?
    private var stepIndex = 0
    private var totalSteps = 0
    private var panel: PermissionGuidePanel?
    private var loop: Task<Void, Never>?
    private var advancing = false
    private var session = 0
    private var countingPoll = false

    init(center: PermissionCenter = .shared, defaults: UserDefaults = .standard) {
        self.center = center
        self.defaults = defaults
    }

    var isActive: Bool { current != nil }

    // MARK: - Entry points

    /// Starts the guide for the given permissions, skipping any already granted.
    func begin(kinds: [PermissionKind]) {
        let pending = kinds.filter { !center.isGranted($0) }
        guard !pending.isEmpty else { return }
        session += 1
        if !countingPoll {
            countingPoll = true
            center.beginPolling()
        }
        queue = pending
        stepIndex = 0
        totalSteps = pending.count
        Preferences.setPermissionGuideInProgress(true, to: defaults)
        showNext()
    }

    /// A restart in the middle of the guide (macOS asks for one after Input
    /// Monitoring and Screen Recording) comes back here.
    func resumeIfNeeded() {
        guard Preferences.permissionGuideInProgress(from: defaults) else { return }
        center.refresh()
        let missing = center.missingRequired
        if missing.isEmpty {
            Preferences.setPermissionGuideInProgress(false, to: defaults)
        } else {
            begin(kinds: missing)
        }
    }

    // MARK: - Steps

    private var stepStartedAt = Date()

    private func showNext() {
        advancing = false
        guard !queue.isEmpty else {
            finish(completed: true)
            return
        }
        let kind = queue.removeFirst()
        current = kind
        stepIndex += 1
        stepStartedAt = Date()

        let panel = ensurePanel()
        panel.show(kind: kind, step: stepIndex, of: totalSteps)
        reposition()
        panel.orderFrontRegardless()
        open(kind)
        startLoop()
    }

    private func open(_ kind: PermissionKind) {
        let session = session
        Task { [weak self] in
            guard let self else { return }
            await self.center.register(kind)
            guard session == self.session else { return }
            // Microphone's request already opens its own pane after a denial,
            // and shows a native prompt the first time.
            if kind != .microphone {
                NSWorkspace.shared.open(kind.settingsURL)
            }
        }
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    private func tick() {
        center.refresh()
        reposition()
        guard let kind = current, !advancing else { return }
        guard center.isGranted(kind) else {
            if kind != .microphone, Date().timeIntervalSince(stepStartedAt) > 20 {
                panel?.showStillWaiting()
            }
            return
        }
        advancing = true
        panel?.showGranted(kind)
        let session = session
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, session == self.session else { return }
            self.showNext()
        }
    }

    private func finish(completed: Bool) {
        loop?.cancel()
        loop = nil
        current = nil
        queue = []
        if countingPoll {
            countingPoll = false
            center.endPolling()
        }
        Preferences.setPermissionGuideInProgress(false, to: defaults)
        guard let panel else { return }
        if completed {
            panel.showAllSet()
            let session = session
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1600))
                guard let self, session == self.session, self.current == nil else { return }
                self.closePanel()
            }
        } else {
            closePanel()
        }
    }

    private func closePanel() {
        panel?.orderOut(nil)
    }

    // MARK: - Panel

    private func ensurePanel() -> PermissionGuidePanel {
        if let panel { return panel }
        let panel = PermissionGuidePanel()
        panel.onClose = { [weak self] in
            self?.session += 1
            self?.finish(completed: false)
        }
        panel.onReopenSettings = { [weak self] in
            guard let kind = self?.current else { return }
            NSWorkspace.shared.open(kind.settingsURL)
        }
        panel.onRestart = {
            // Leave `inProgress` set: the relaunched app resumes with whatever
            // is still missing.
            AppRelauncher.relaunch()
        }
        self.panel = panel
        return panel
    }

    private func reposition() {
        guard let panel else { return }
        let settings = SystemSettingsLocator.frame()
        let screen = NSScreen.screens.first { screen in
            settings.map { screen.frame.intersects($0) } ?? false
        } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let origin = GuidePlacement.origin(
            guideSize: panel.frame.size,
            settingsFrame: settings,
            visibleFrame: visible
        )
        if panel.frame.origin != origin {
            panel.setFrameOrigin(origin)
        }
    }
}

// MARK: - System Settings window

enum SystemSettingsLocator {
    private static let bundleID = "com.apple.systempreferences"

    /// The on-screen System Settings window in AppKit coordinates, if one is
    /// open. Window bounds and owners are readable without Screen Recording.
    @MainActor
    static func frame() -> CGRect? {
        guard
            let info = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
            ) as? [[String: Any]],
            let primaryHeight = NSScreen.screens.first?.frame.height
        else { return nil }

        var best: CGRect?
        for window in info {
            guard
                (window[kCGWindowLayer as String] as? Int) == 0,
                let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID,
                let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                bounds.width > 200, bounds.height > 200
            else { continue }
            if bounds.width * bounds.height > (best.map { $0.width * $0.height } ?? 0) {
                best = bounds
            }
        }
        return best.map {
            ScreenGeometry.appKitFrame(fromQuartz: $0, primaryScreenHeight: primaryHeight)
        }
    }
}

// MARK: - Copy

extension PermissionKind {
    /// What to do in System Settings, in one or two plain sentences.
    var guideSteps: String {
        switch self {
        case .accessibility:
            Self.listSteps(list: "Accessibility", restart: false)
        case .inputMonitoring:
            Self.listSteps(list: "Input Monitoring", restart: true)
        case .screenRecording:
            Self.listSteps(list: "Screen Recording", restart: true)
        case .microphone:
            "Click Allow in the prompt. If you already said no, turn on pluma in the Microphone list."
        }
    }

    /// The Privacy lists don't accept a drop directly: the reliable route is
    /// "+", then dragging the icon into the file window that opens. An entry
    /// left by an older build looks enabled but no longer works, so it has to
    /// be removed first.
    private static func listSteps(list: String, restart: Bool) -> String {
        var text = """
        1. If pluma is already in the \(list) list, select it and click \u{2212} to remove it. An entry from an older version looks on but doesn't work.
        2. Click + under the list. In the window that opens, drag the icon below into it, then click Open.
        3. Turn the switch next to pluma on.
        """
        if restart { text += "\n4. Click Restart pluma." }
        return text
    }

    /// Microphone is answered in a native prompt, so there is nothing to drag.
    var offersDraggableIcon: Bool { self != .microphone }
}

// MARK: - The floating guide

@MainActor
final class PermissionGuidePanel: NSPanel {
    var onClose: (() -> Void)?
    var onReopenSettings: (() -> Void)?
    var onRestart: (() -> Void)?

    private static let width: CGFloat = 372
    private static let padding: CGFloat = 18

    private let eyebrow = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let stepsLabel = NSTextField(wrappingLabelWithString: "")
    private let iconView = DraggableAppIconView()
    private let dragCaption = NSTextField(wrappingLabelWithString: "")
    private let statusDot = NSImageView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let dragRow = NSStackView()
    private let buttonRow = NSStackView()
    private let reopenButton = NSButton()
    private let restartButton = NSButton()
    private let closeButton = NSButton()

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        setAccessibilityLabel("pluma permission guide")
        buildContent()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // MARK: Content

    private func buildContent() {
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true
        contentView = background

        eyebrow.font = .systemFont(ofSize: 11, weight: .semibold)
        eyebrow.textColor = .secondaryLabelColor

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.preferredMaxLayoutWidth = Self.width - 2 * Self.padding - 28

        stepsLabel.font = .systemFont(ofSize: 13)
        stepsLabel.textColor = .labelColor
        stepsLabel.preferredMaxLayoutWidth = Self.width - 2 * Self.padding

        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.toolTip = "Drag into the window that opens when you click +"
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 52),
            iconView.heightAnchor.constraint(equalToConstant: 52)
        ])

        dragCaption.font = .systemFont(ofSize: 12)
        dragCaption.textColor = .secondaryLabelColor
        dragCaption.stringValue = "Drag this into the window that opens when you click +."
        dragCaption.preferredMaxLayoutWidth = Self.width - 2 * Self.padding - 52 - 12

        dragRow.orientation = .horizontal
        dragRow.alignment = .centerY
        dragRow.spacing = 12
        dragRow.addArrangedSubview(iconView)
        dragRow.addArrangedSubview(dragCaption)

        statusDot.imageScaling = .scaleProportionallyDown
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 14),
            statusDot.heightAnchor.constraint(equalToConstant: 14)
        ])
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.preferredMaxLayoutWidth = Self.width - 2 * Self.padding - 24
        statusLabel.textColor = .secondaryLabelColor
        let statusRow = NSStackView(views: [statusDot, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6

        reopenButton.title = "Open Settings"
        reopenButton.bezelStyle = .rounded
        reopenButton.controlSize = .regular
        reopenButton.target = self
        reopenButton.action = #selector(reopenSettings)

        restartButton.title = "Restart pluma"
        restartButton.bezelStyle = .rounded
        restartButton.keyEquivalent = "\r"
        restartButton.target = self
        restartButton.action = #selector(restart)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8
        buttonRow.addArrangedSubview(reopenButton)
        buttonRow.addArrangedSubview(spacer)
        buttonRow.addArrangedSubview(restartButton)

        closeButton.image = NSImage(
            systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close guide"
        )
        closeButton.isBordered = false
        closeButton.contentTintColor = .tertiaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.setAccessibilityLabel("Close guide")
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(equalToConstant: 20),
            closeButton.heightAnchor.constraint(equalToConstant: 20)
        ])

        // A flexible spacer keeps the close button at the right edge.
        let titleSpacer = NSView()
        titleSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        let titleRow = NSStackView(views: [titleLabel, titleSpacer, closeButton])
        titleRow.distribution = .fill
        titleRow.orientation = .horizontal
        titleRow.alignment = .top
        titleRow.spacing = 8

        let stack = NSStackView(views: [eyebrow, titleRow, stepsLabel, dragRow, statusRow, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: eyebrow)
        stack.setCustomSpacing(14, after: dragRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: Self.padding),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -Self.padding),
            stack.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.padding),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -Self.padding),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            titleRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    // MARK: State

    func show(kind: PermissionKind, step: Int, of total: Int) {
        eyebrow.stringValue = total > 1 ? "STEP \(step) OF \(total)" : "SET UP PLUMA"
        titleLabel.stringValue = kind.guideTitle
        stepsLabel.stringValue = kind.guideSteps
        dragRow.isHidden = !kind.offersDraggableIcon
        reopenButton.isHidden = kind == .microphone
        restartButton.isHidden = !kind.needsRelaunchAfterGrant
        setStatus(symbol: "circle.dotted", color: .systemOrange, text: "Waiting for you to turn it on…")
        resize()
    }

    func showStillWaiting() {
        setStatus(
            symbol: "exclamationmark.circle.fill", color: .systemOrange,
            text: "Still not allowed. Remove any old pluma entry with \u{2212}, then add it again.")
    }

    func showGranted(_ kind: PermissionKind) {
        setStatus(symbol: "checkmark.circle.fill", color: .systemGreen, text: "\(kind.title) allowed")
    }

    func showAllSet() {
        eyebrow.stringValue = "SET UP PLUMA"
        titleLabel.stringValue = "You're all set"
        stepsLabel.stringValue = "pluma has the access it needs."
        dragRow.isHidden = true
        buttonRow.isHidden = true
        setStatus(symbol: "checkmark.circle.fill", color: .systemGreen, text: "Done")
        resize()
    }

    private func setStatus(symbol: String, color: NSColor, text: String) {
        statusDot.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        statusDot.contentTintColor = color
        statusLabel.stringValue = text
    }

    private func resize() {
        buttonRow.isHidden = false
        contentView?.layoutSubtreeIfNeeded()
        let height = contentView?.fittingSize.height ?? 220
        setContentSize(NSSize(width: Self.width, height: max(height, 120)))
    }

    // MARK: Actions

    @objc private func reopenSettings() { onReopenSettings?() }
    @objc private func restart() { onRestart?() }
    @objc private func closeTapped() { onClose?() }
}

// MARK: - Draggable app icon

/// pluma's icon as a drag source for the Privacy list's file drop: dragging it
/// adds the app bundle exactly as the "+" button would.
private final class DraggableAppIconView: NSImageView, NSDraggingSource {
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}
