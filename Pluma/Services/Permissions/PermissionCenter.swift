import AVFoundation
import AppKit
import ApplicationServices
import CoreGraphics

/// One observable answer to "which macOS permissions does pluma have right
/// now?", plus what the enabled features need. The per-feature trackers
/// (`AccessibilityPermission`, `MicrophonePermission`, `ScreenContextProvider`)
/// keep their own state for their features; this reads the system directly and
/// nudges them so they react at once when a grant lands.
@MainActor
final class PermissionCenter: ObservableObject {
    static let shared = PermissionCenter()

    @Published private(set) var granted: [PermissionKind: Bool]

    private let defaults: UserDefaults
    private var pollTask: Task<Void, Never>?
    private var fastPollers = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        granted = Self.snapshot()
    }

    nonisolated static func isGranted(_ kind: PermissionKind) -> Bool {
        switch kind {
        case .accessibility: AXIsProcessTrusted()
        case .inputMonitoring: CGPreflightListenEventAccess()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    nonisolated static func snapshot() -> [PermissionKind: Bool] {
        Dictionary(uniqueKeysWithValues: PermissionKind.allCases.map { ($0, isGranted($0)) })
    }

    func isGranted(_ kind: PermissionKind) -> Bool {
        granted[kind] ?? false
    }

    /// What the user's enabled features use, in guide order.
    var requirements: [PermissionRequirement] {
        PermissionPlan.requirements(for: .current(from: defaults))
    }

    var missingRequired: [PermissionKind] {
        PermissionPlan.missingRequired(for: .current(from: defaults), granted: granted)
    }

    var hasMissingRequired: Bool {
        !missingRequired.isEmpty
    }

    func refresh() {
        let fresh = Self.snapshot()
        if fresh != granted { granted = fresh }
        AccessibilityPermission.shared.refresh()
        MicrophonePermission.shared.refresh()
        ScreenContextProvider.shared.refresh()
    }

    // MARK: - Polling

    /// Starts the slow background refresh (5 s) so menus and badges are never
    /// far behind. Safe to call more than once.
    func start() {
        guard pollTask == nil else { return }
        let missing = missingRequired.map(\.rawValue).joined(separator: ",")
        DebugLog.log("setup: missing required permissions = \(missing.isEmpty ? "none" : missing)", at: .quiet)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let seconds = self.fastPollers > 0 ? 1 : 5
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                self.refresh()
            }
        }
    }

    /// Refresh every second while something on screen is waiting for a grant.
    func beginPolling() {
        fastPollers += 1
        start()
        refresh()
    }

    func endPolling() {
        fastPollers = max(0, fastPollers - 1)
    }

    // MARK: - Asking

    /// Makes macOS list pluma and, where macOS has a prompt for it, shows that
    /// prompt. A switch can only be flipped for an app that is in the list, so
    /// this is what turns "I can't find pluma" into "here is its switch".
    /// Opening the Settings pane is the caller's job.
    func register(_ kind: PermissionKind) async {
        switch kind {
        case .accessibility:
            AccessibilityPermission.shared.requestPrompt()
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .microphone:
            // Shows the native prompt the first time; after a denial it opens
            // the Microphone pane itself.
            await MicrophonePermission.shared.request()
        }
        refresh()
    }
}
