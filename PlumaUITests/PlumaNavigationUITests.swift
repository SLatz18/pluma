import XCTest

@MainActor
final class PlumaNavigationUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "--pluma-ui-openai-state", "missing",
            "-pluma.useClassicSidebar", "NO",
            "-pluma.developerModeEnabled", "NO"
        ]
        app.launch()
    }

    func testOverviewNavigatesToAllAutomationFlows() {
        XCTAssertTrue(app.descendants(matching: .any)["overview-page"].waitForExistence(timeout: 5))

        for feature in ["rewrite", "autocomplete", "dictation", "reader"] {
            let overviewCard = app.descendants(matching: .any)["overview-\(feature)"]
            XCTAssertTrue(overviewCard.waitForExistence(timeout: 2))
            overviewCard.click()
            XCTAssertTrue(
                app.descendants(matching: .any)["\(feature)-page"].waitForExistence(timeout: 2)
            )
            app.descendants(matching: .any)["nav-overview"].click()
        }
    }

    func testCompactAndClassicHaveDistinctNavigationAndSharedSettings() {
        let gear = app.descendants(matching: .any)["open-compact-settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 5))
        gear.click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-general"].waitForExistence(timeout: 2))
        let controls = app.descendants(matching: .any)
        XCTAssertFalse(controls["nav-general"].exists)
        for group in ["ai", "writing", "keyboard", "privacy", "developer"] {
            XCTAssertTrue(controls["compact-section-\(group)"].isHittable)
        }
        XCTAssertFalse(controls["compact-caps-shortcuts"].exists)
        controls["compact-section-keyboard"].click()
        XCTAssertTrue(controls["caps-tap-duration"].waitForExistence(timeout: 2))
        XCTAssertTrue(controls["keyboard-clipboardHistory"].firstMatch.exists)
        controls["compact-section-keyboard"].click()
        controls["compact-section-privacy"].click()
        XCTAssertTrue(controls["compact-data-details"].waitForExistence(timeout: 2))
        controls["compact-section-developer"].click()
        XCTAssertTrue(controls["compact-developer-mode"].waitForExistence(timeout: 2))
        XCTAssertFalse(controls["classic-sidebar-flag"].exists)
        XCTAssertFalse(controls["compact-caps-shortcuts"].exists)

        app.terminate()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES",
                               "--pluma-ui-openai-state", "missing", "-pluma.useClassicSidebar", "YES"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["nav-general"].waitForExistence(timeout: 5))
        XCTAssertFalse(gear.exists)
        app.descendants(matching: .any)["nav-general"].click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-general"].waitForExistence(timeout: 2))
        XCTAssertTrue(controls["classic-sidebar-flag"].exists)
    }

    func testCompactSupportsKeyboardTraversalAtMinimumWindowSize() {
        let overview = app.descendants(matching: .any)["nav-overview"]
        XCTAssertTrue(overview.waitForExistence(timeout: 5))
        overview.click()
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(app.descendants(matching: .any)["rewrite-page"].waitForExistence(timeout: 2))
    }

    func testGearDoneAndEscapeReturnToReaderWithDraftIntact() {
        let controls = app.descendants(matching: .any)
        let gear = controls["open-compact-settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 5))
        controls["nav-reader"].click()
        let draft = controls["compact-reader-preview"]
        XCTAssertTrue(draft.waitForExistence(timeout: 2))
        draft.click()
        draft.typeText("Keep this draft")
        let size = app.windows.firstMatch.frame.size
        gear.click()
        XCTAssertTrue(controls["settings-general"].waitForExistence(timeout: 2))
        XCTAssertEqual(app.windows.firstMatch.frame.size, size)
        XCTAssertTrue(controls["nav-reader"].exists)
        XCTAssertFalse(controls["contextual-back-reader"].exists)
        gear.click()
        XCTAssertTrue(draft.waitForExistence(timeout: 2))
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(controls["settings-general"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(draft.waitForExistence(timeout: 2))
        gear.click()
        controls["close-compact-settings"].click()
        XCTAssertTrue(draft.waitForExistence(timeout: 2))
        XCTAssertEqual(draft.value as? String, "Keep this draft")
    }

    func testCompactPreviewActionsStayInsideTheirTools() {
        let controls = app.descendants(matching: .any)
        XCTAssertTrue(controls["nav-autocomplete"].waitForExistence(timeout: 5))
        controls["nav-autocomplete"].click()
        XCTAssertTrue(controls["sample-word"].waitForExistence(timeout: 2))
        controls["sample-word"].click()
        controls["sample-all"].click()
        XCTAssertFalse(controls["sample-word"].exists)
        controls["sample-replay"].click()
        XCTAssertTrue(controls["sample-word"].waitForExistence(timeout: 2))
        controls["nav-rewrite"].click()
        XCTAssertTrue(controls["compact-recipe-reset"].waitForExistence(timeout: 2))
        controls["nav-reader"].click()
        XCTAssertTrue(controls["compact-reader-sample"].waitForExistence(timeout: 2))
        controls["compact-reader-preview"].click()
        controls["compact-reader-preview"].typeText("My draft")
        XCTAssertFalse(controls["compact-reader-sample"].exists)
    }

    func testGearExposesCloudAccessAndWritingInPlace() {
        let controls = app.descendants(matching: .any)
        XCTAssertTrue(controls["open-compact-settings"].waitForExistence(timeout: 5))
        controls["open-compact-settings"].click()
        let size = app.windows.firstMatch.frame.size
        controls["compact-section-ai"].click()
        XCTAssertTrue(controls["ai-endpoint-choice"].waitForExistence(timeout: 2))
        XCTAssertTrue(controls["ai-endpoint-choice"].isHittable)
        XCTAssertTrue(controls["ai-writing-engine"].exists)
        controls["compact-section-ai"].click()
        controls["compact-section-writing"].click()
        XCTAssertTrue(controls["compact-spelling-engine"].waitForExistence(timeout: 2))
        XCTAssertFalse(controls["ai-endpoint-choice"].exists)
        XCTAssertEqual(app.windows.firstMatch.frame.size, size)
    }

    func testWritingSettingsReturnToTheToolThatOpenedThem() {
        let controls = app.descendants(matching: .any)
        for tool in ["autocomplete", "dictation"] {
            XCTAssertTrue(controls["nav-\(tool)"].waitForExistence(timeout: 5))
            controls["nav-\(tool)"].click()
            if tool == "dictation" {
                XCTAssertTrue(controls["dictation-transcript-placement"].waitForExistence(timeout: 2))
            }
            controls["shared-setting-writing"].click()
            XCTAssertTrue(controls["settings-writing"].waitForExistence(timeout: 2))
            XCTAssertTrue(controls["compact-spelling-engine"].exists)
            controls["close-compact-settings"].click()
            XCTAssertTrue(controls["\(tool)-page"].waitForExistence(timeout: 2))
        }
    }

    func testAIControlCenterRoutesToDictationAndBackToExactSection() {
        let ai = app.descendants(matching: .any)["shared-setting-ai"]
        XCTAssertTrue(ai.waitForExistence(timeout: 5))
        ai.click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-ai"].waitForExistence(timeout: 3))

        let openDictation = app.descendants(matching: .any)["ai-open-dictation"]
        XCTAssertTrue(openDictation.waitForExistence(timeout: 3))
        openDictation.click()

        XCTAssertTrue(
            app.descendants(matching: .any)["dictation-engine-controls"]
                .waitForExistence(timeout: 3)
        )
        let back = app.descendants(matching: .any)["contextual-back-ai"]
        XCTAssertTrue(back.waitForExistence(timeout: 2))
        back.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["ai-dictation-settings"]
                .waitForExistence(timeout: 3)
        )
    }

    // A shared-setting link must land on the page it names, not a generic
    // settings surface.
    func testSharedSettingLinkOpensThePageItNames() {
        XCTAssertTrue(app.descendants(matching: .any)["overview-page"].waitForExistence(timeout: 5))

        let privacyLink = app.descendants(matching: .any)["shared-setting-privacy"]
        XCTAssertTrue(privacyLink.waitForExistence(timeout: 2))
        privacyLink.click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-privacy"].waitForExistence(timeout: 3))

        app.descendants(matching: .any)["nav-overview"].click()
        let aiLink = app.descendants(matching: .any)["shared-setting-ai"]
        XCTAssertTrue(aiLink.waitForExistence(timeout: 2))
        aiLink.click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-ai"].waitForExistence(timeout: 3))
    }

    // The app runs as an accessory with no main menu when every window is
    // closed, so the menu bar extra is the only route to Settings from a cold
    // start.
    func testMenuBarExtraOffersSettings() {
        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 5))
        statusItem.click()

        let settingsItem = app.menuItems["Settings…"]
        XCTAssertTrue(settingsItem.waitForExistence(timeout: 3))
        settingsItem.click()

        XCTAssertTrue(app.descendants(matching: .any)["settings-general"].waitForExistence(timeout: 3))
    }
}
