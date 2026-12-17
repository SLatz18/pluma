import XCTest
@testable import Pluma

/// The guided permission setup must ask for exactly what the user's enabled
/// features need — never an unrelated permission — and must place its helper
/// panel where it is useful and visible.
final class PermissionPlanTests: XCTestCase {
    private func kinds(_ use: FeatureUse) -> [PermissionKind] {
        PermissionPlan.requirements(for: use).map(\.kind)
    }

    // MARK: - What each feature needs

    func testNothingEnabledAsksForNothing() {
        XCTAssertTrue(PermissionPlan.requirements(for: FeatureUse()).isEmpty)
    }

    func testAutocompleteNeedsOnlyAccessibility() {
        XCTAssertEqual(kinds(FeatureUse(autocomplete: true)), [.accessibility])
    }

    func testReaderNeedsOnlyAccessibility() {
        XCTAssertEqual(kinds(FeatureUse(reader: true)), [.accessibility])
    }

    func testCapsShortcutsNeedAccessibilityAndInputMonitoring() {
        XCTAssertEqual(
            PermissionPlan.requirements(for: FeatureUse(capsShortcuts: true)),
            [
                PermissionRequirement(kind: .accessibility, need: .required),
                PermissionRequirement(kind: .inputMonitoring, need: .required)
            ]
        )
    }

    func testDictationNeedsAccessibilityAndMicrophone() {
        XCTAssertEqual(
            kinds(FeatureUse(dictation: true)),
            [.accessibility, .microphone]
        )
    }

    /// Screen context only matters to features that read the screen, and it is
    /// always optional — they work without it.
    func testScreenRecordingIsOptionalAndOnlyWithAFeatureThatUsesIt() {
        XCTAssertTrue(
            kinds(FeatureUse(screenContext: true)).isEmpty,
            "screen context with no feature to use it asks for nothing"
        )
        XCTAssertFalse(kinds(FeatureUse(screenContext: true, reader: true)).contains(.screenRecording))

        let requirements = PermissionPlan.requirements(
            for: FeatureUse(autocomplete: true, screenContext: true)
        )
        XCTAssertEqual(
            requirements.first { $0.kind == .screenRecording }?.need,
            .optional
        )
        XCTAssertEqual(
            PermissionPlan.requirements(for: FeatureUse(screenContext: true, dictation: true))
                .first { $0.kind == .screenRecording }?.need,
            .optional
        )
    }

    func testEverythingOnIsDeduplicatedAndInAStableOrder() {
        let everything = FeatureUse(
            autocomplete: true, screenContext: true, dictation: true,
            reader: true, capsShortcuts: true
        )
        XCTAssertEqual(
            kinds(everything),
            [.accessibility, .inputMonitoring, .screenRecording, .microphone]
        )
    }

    func testMissingRequiredIgnoresOptionalAndGrantedPermissions() {
        let use = FeatureUse(autocomplete: true, screenContext: true, dictation: true)
        let missing = PermissionPlan.missingRequired(
            for: use,
            granted: [.accessibility: true, .microphone: false, .screenRecording: false]
        )
        XCTAssertEqual(missing, [.microphone])
    }

    func testFeatureUseReadsPreferences() throws {
        let suite = "pluma.tests.permissionplan.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(FeatureUse.current(from: defaults), FeatureUse())

        defaults.set(true, forKey: Preferences.capsShortcutsEnabledKey)
        defaults.set(true, forKey: Preferences.dictationEnabledKey)
        let use = FeatureUse.current(from: defaults)
        XCTAssertTrue(use.capsShortcuts)
        XCTAssertTrue(use.dictation)
        XCTAssertFalse(use.autocomplete)
    }

    // MARK: - Kinds

    func testOnlyPermissionsMacOSAppliesToANewProcessAskForARestart() {
        XCTAssertTrue(PermissionKind.screenRecording.needsRelaunchAfterGrant)
        XCTAssertTrue(PermissionKind.inputMonitoring.needsRelaunchAfterGrant)
        XCTAssertFalse(PermissionKind.accessibility.needsRelaunchAfterGrant)
        XCTAssertFalse(PermissionKind.microphone.needsRelaunchAfterGrant)
    }

    func testEveryKindOpensItsOwnPrivacyPane() {
        let expected: [PermissionKind: String] = [
            .accessibility: "Privacy_Accessibility",
            .inputMonitoring: "Privacy_ListenEvent",
            .screenRecording: "Privacy_ScreenCapture",
            .microphone: "Privacy_Microphone"
        ]
        for kind in PermissionKind.allCases {
            XCTAssertTrue(
                kind.settingsURL.absoluteString.hasSuffix(expected[kind] ?? "?"),
                "\(kind) → \(kind.settingsURL)"
            )
        }
    }

    // MARK: - Guide panel placement

    private let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    private let guide = CGSize(width: 360, height: 180)

    func testPlacedBelowSystemSettingsWhenThereIsRoom() {
        let settings = CGRect(x: 400, y: 400, width: 700, height: 500)
        let origin = GuidePlacement.origin(guideSize: guide, settingsFrame: settings, visibleFrame: screen)
        XCTAssertEqual(origin.y, 400 - 12 - 180, "just below, with a gap")
        XCTAssertEqual(origin.x, settings.midX - 180, "centred under the window")
    }

    func testBesideSystemSettingsWhenThereIsNoRoomBelow() {
        let settings = CGRect(x: 200, y: 20, width: 700, height: 900)
        let origin = GuidePlacement.origin(guideSize: guide, settingsFrame: settings, visibleFrame: screen)
        XCTAssertEqual(origin.x, settings.maxX + 12, "to the right")
        XCTAssertGreaterThanOrEqual(origin.y, screen.minY)
    }

    func testStaysOnScreenWhenSettingsFillsTheScreen() {
        let origin = GuidePlacement.origin(guideSize: guide, settingsFrame: screen, visibleFrame: screen)
        let frame = CGRect(origin: origin, size: guide)
        XCTAssertTrue(screen.contains(frame), "\(frame) must stay inside \(screen)")
    }

    func testClampedHorizontallyNearTheScreenEdge() {
        let settings = CGRect(x: 1400, y: 500, width: 500, height: 400)
        let origin = GuidePlacement.origin(guideSize: guide, settingsFrame: settings, visibleFrame: screen)
        XCTAssertLessThanOrEqual(origin.x + guide.width, screen.maxX)
    }

    func testWithoutASettingsWindowSitsNearTheBottomCentre() {
        let origin = GuidePlacement.origin(guideSize: guide, settingsFrame: nil, visibleFrame: screen)
        XCTAssertEqual(origin.x, screen.midX - 180)
        XCTAssertTrue(screen.contains(CGRect(origin: origin, size: guide)))
    }

    // MARK: - Coordinates

    /// Quartz window bounds have a top-left origin; AppKit's is bottom-left.
    func testQuartzToAppKitFlipsVertically() {
        let quartz = CGRect(x: 100, y: 50, width: 700, height: 500)
        let appKit = ScreenGeometry.appKitFrame(fromQuartz: quartz, primaryScreenHeight: 1000)
        XCTAssertEqual(appKit, CGRect(x: 100, y: 450, width: 700, height: 500))
    }
}
