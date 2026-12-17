import XCTest
@testable import Pluma

@MainActor
final class MainNavigationTests: XCTestCase {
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
