import CoreGraphics
import Foundation

/// A macOS privacy permission pluma can need.
enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case inputMonitoring
    case screenRecording
    case microphone

    var id: String { rawValue }

    /// The name of the pane's list in System Settings.
    var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        case .screenRecording: "Screen Recording"
        case .microphone: "Microphone"
        }
    }

    var symbolName: String {
        switch self {
        case .accessibility: "cursorarrow.rays"
        case .inputMonitoring: "keyboard"
        case .screenRecording: "display"
        case .microphone: "mic"
        }
    }

    /// Why pluma needs it, in the words shown *before* the user is sent to
    /// System Settings.
    var reason: String {
        switch self {
        case .accessibility:
            "Lets pluma read the text field you're in, show suggestions at your cursor, and insert what you rewrite or dictate."
        case .inputMonitoring:
            "Lets pluma notice when you hold Caps with a letter, so Caps shortcuts like ⇪E work."
        case .screenRecording:
            "Lets pluma read nearby on-screen terms to improve suggestions and dictation. Screen contents are never stored."
        case .microphone:
            "Lets pluma hear you while you hold the dictation shortcut."
        }
    }

    /// The headline on the floating guide.
    var guideTitle: String {
        switch self {
        case .accessibility: "Allow pluma to work with your text"
        case .inputMonitoring: "Allow pluma to see the Caps shortcut"
        case .screenRecording: "Allow pluma to read nearby text"
        case .microphone: "Allow pluma to hear you dictate"
        }
    }

    var settingsPane: String {
        switch self {
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        case .screenRecording: "Privacy_ScreenCapture"
        case .microphone: "Privacy_Microphone"
        }
    }

    var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsPane)")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")
    }

    /// macOS applies these to a freshly launched process only (System Settings
    /// offers "Quit & Reopen"), so the guide offers a restart instead of
    /// waiting for a change that will not arrive.
    var needsRelaunchAfterGrant: Bool {
        switch self {
        case .screenRecording, .inputMonitoring: true
        case .accessibility, .microphone: false
        }
    }
}

/// Which features the user has turned on. Permissions are derived from this so
/// the guide never asks for something no enabled feature uses.
struct FeatureUse: Equatable, Sendable {
    var autocomplete = false
    var screenContext = false
    var dictation = false
    var reader = false
    var capsShortcuts = false

    static func current(from defaults: UserDefaults = .standard) -> FeatureUse {
        FeatureUse(
            autocomplete: Preferences.autocompleteEnabled(from: defaults),
            screenContext: Preferences.screenContextEnabled(from: defaults),
            dictation: Preferences.dictationEnabled(from: defaults),
            reader: Preferences.readerEnabled(from: defaults),
            capsShortcuts: Preferences.capsShortcutsEnabled(from: defaults)
        )
    }
}

enum PermissionNeed: Sendable {
    /// A feature the user turned on cannot work without it.
    case required
    /// Features work without it, just with less context.
    case optional
}

struct PermissionRequirement: Equatable, Sendable {
    let kind: PermissionKind
    let need: PermissionNeed
}

enum PermissionPlan {
    /// Permissions the enabled features use, in the order the guide walks
    /// them. Each appears at most once.
    static func requirements(for use: FeatureUse) -> [PermissionRequirement] {
        var result: [PermissionRequirement] = []
        if use.autocomplete || use.dictation || use.reader || use.capsShortcuts {
            result.append(.init(kind: .accessibility, need: .required))
        }
        if use.capsShortcuts {
            result.append(.init(kind: .inputMonitoring, need: .required))
        }
        if use.screenContext && (use.autocomplete || use.dictation) {
            result.append(.init(kind: .screenRecording, need: .optional))
        }
        if use.dictation {
            result.append(.init(kind: .microphone, need: .required))
        }
        return result
    }

    static func missingRequired(
        for use: FeatureUse, granted: [PermissionKind: Bool]
    ) -> [PermissionKind] {
        requirements(for: use)
            .filter { $0.need == .required && granted[$0.kind] != true }
            .map(\.kind)
    }
}

// MARK: - Guide panel geometry

enum ScreenGeometry {
    /// Window bounds from CoreGraphics have a top-left origin; AppKit's is
    /// bottom-left and measured from the primary screen's height.
    static func appKitFrame(fromQuartz rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryScreenHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

enum GuidePlacement {
    /// Where to put the floating guide so it sits next to System Settings
    /// without covering it: below, else right, else left, else over its bottom
    /// edge. Always fully inside `visibleFrame`.
    static func origin(
        guideSize: CGSize,
        settingsFrame: CGRect?,
        visibleFrame: CGRect,
        gap: CGFloat = 12
    ) -> CGPoint {
        func clampX(_ x: CGFloat) -> CGFloat {
            min(max(x, visibleFrame.minX), visibleFrame.maxX - guideSize.width)
        }
        func clampY(_ y: CGFloat) -> CGFloat {
            min(max(y, visibleFrame.minY), visibleFrame.maxY - guideSize.height)
        }
        guard let settings = settingsFrame else {
            return CGPoint(
                x: clampX(visibleFrame.midX - guideSize.width / 2),
                y: clampY(visibleFrame.minY + 60)
            )
        }
        let below = settings.minY - gap - guideSize.height
        if below >= visibleFrame.minY {
            return CGPoint(x: clampX(settings.midX - guideSize.width / 2), y: below)
        }
        let right = settings.maxX + gap
        if right + guideSize.width <= visibleFrame.maxX {
            return CGPoint(x: right, y: clampY(settings.maxY - guideSize.height))
        }
        let left = settings.minX - gap - guideSize.width
        if left >= visibleFrame.minX {
            return CGPoint(x: left, y: clampY(settings.maxY - guideSize.height))
        }
        return CGPoint(
            x: clampX(settings.midX - guideSize.width / 2),
            y: clampY(visibleFrame.minY + 24)
        )
    }
}
