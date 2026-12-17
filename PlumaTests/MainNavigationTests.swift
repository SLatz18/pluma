import XCTest
@testable import Pluma

@MainActor
final class MainNavigationTests: XCTestCase {
    func testCompactSettingsOrderAndInitialSection() {
        XCTAssertEqual(CompactSettingsGroup.allCases, [.ai, .writing, .keyboard, .privacy, .developer])
        XCTAssertNil(CompactSettingsGroup(destination: .general))
        XCTAssertEqual(CompactSettingsGroup(destination: .ai), .ai)
        XCTAssertEqual(CompactSettingsGroup(destination: .writing), .writing)
        XCTAssertEqual(CompactSettingsGroup(destination: .privacy), .privacy)
    }

    func testGearOpensDirectlyAndReturnsToEveryTool() {
        let navigation = MainNavigation()
        for tool in MainPage.tools {
            navigation.select(tool)
            navigation.toggleSettings()
            XCTAssertTrue(navigation.showingSettings)
            XCTAssertEqual(navigation.page, .general)
            XCTAssertNil(navigation.returnPage(from: .general))
            navigation.toggleSettings()
            XCTAssertEqual(navigation.page, tool)
            XCTAssertFalse(navigation.showingSettings)
        }
    }

    func testRepeatedSettingsCommandsAndSectionChangesKeepTheLastTool() {
        let navigation = MainNavigation()
        for section in MainPage.settings(unlocked: true) {
            navigation.select(.reader)
            navigation.navigate(to: .general)
            navigation.navigate(to: .general)
            navigation.select(section)
            navigation.closeSettings()
            XCTAssertEqual(navigation.page, .reader)
            XCTAssertNil(navigation.focus)
        }
    }

    func testPickingAnotherToolReplacesTheSettingsReturnDestination() {
        let navigation = MainNavigation()
        navigation.select(.rewrite)
        navigation.toggleSettings()
        navigation.select(.dictation)
        navigation.closeSettings()
        XCTAssertEqual(navigation.page, .dictation)
        navigation.select(.privacy)
        navigation.closeSettings()
        XCTAssertEqual(navigation.page, .dictation)
    }

    func testClosingAdvancedSettingsRestoresTheSourceControl() {
        let navigation = MainNavigation()
        navigation.select(.reader)
        navigation.navigate(to: .ai, focus: .aiOpenAIKey,
                            returningTo: .reader, returnFocus: .readerSpeech)
        navigation.closeSettings()
        XCTAssertEqual(navigation.page, .reader)
        XCTAssertEqual(navigation.focus, .readerSpeech)
        XCTAssertFalse(navigation.canReturn(from: .ai))
    }

    func testBothWindowLayoutsExposeEveryToolAndGateDeveloperSettings() {
        XCTAssertEqual(MainPage.tools, [.overview, .rewrite, .autocomplete, .dictation, .reader])
        XCTAssertEqual(MainPage.settings(unlocked: false), [.general, .ai, .writing, .privacy])
        let unlocked = MainPage.tools + MainPage.settings(unlocked: true)
        XCTAssertEqual(unlocked, MainPage.allCases)
        XCTAssertEqual(Set(unlocked).count, unlocked.count)
    }

    func testPreviewAcceptsNextWordThenRemainingPhraseOnce() {
        var preview = SuggestionSample()
        XCTAssertEqual(preview.suggestion, "after the meeting.")
        preview.accept(all: false)
        XCTAssertEqual(preview.text, "I’ll send the notes after")
        XCTAssertEqual(preview.suggestion, "the meeting.")
        preview.accept(all: true)
        preview.accept(all: false)
        XCTAssertEqual(preview.suggestion, "")
        XCTAssertEqual(preview.text, "I’ll send the notes after the meeting.")
    }

    func testPreviewWordAndWholePhraseAcceptanceAgree() {
        var words = SuggestionSample()
        var phrase = SuggestionSample()
        for _ in 0..<3 { words.accept(all: false) }
        phrase.accept(all: true)
        XCTAssertEqual(words.text, phrase.text)
        XCTAssertTrue(words.suggestion.isEmpty)
    }

    func testAIToFeatureRouteReturnsToExactAISection() {
        let navigation = MainNavigation()

        navigation.navigate(
            to: .dictation,
            focus: .dictationEngines,
            returningTo: .ai,
            returnFocus: .aiDictation
        )

        XCTAssertEqual(navigation.page, .dictation)
        XCTAssertEqual(navigation.focus, .dictationEngines)
        XCTAssertTrue(navigation.canReturn(from: .dictation))

        navigation.goBack(from: .dictation)

        XCTAssertEqual(navigation.page, .ai)
        XCTAssertEqual(navigation.focus, .aiDictation)
        XCTAssertFalse(navigation.canReturn(from: .dictation))
    }

    func testDirectSidebarSelectionClearsContextualRoute() {
        let navigation = MainNavigation()
        navigation.navigate(
            to: .reader,
            focus: .readerSpeech,
            returningTo: .ai,
            returnFocus: .aiReader
        )

        navigation.select(.privacy)

        XCTAssertEqual(navigation.page, .privacy)
        XCTAssertNil(navigation.focus)
        XCTAssertFalse(navigation.canReturn(from: .reader))
    }
}
