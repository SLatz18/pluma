import XCTest
@testable import Pluma

final class ScreenContextKeywordsTests: XCTestCase {
    private let focused = ContextWindow(
        pid: 42, frame: CGRect(x: 50, y: 80, width: 600, height: 500), title: "Messages"
    )

    func testSmallerFocusedWindowWinsRegardlessOfListOrder() {
        let background = ContextWindow(
            pid: 42, frame: CGRect(x: 0, y: 0, width: 1300, height: 900), title: "Messages"
        )
        XCTAssertEqual(focused.matchingIndex(in: [background, focused]), 1)
        XCTAssertEqual(focused.matchingIndex(in: [focused, background]), 0)
        XCTAssertNil(focused.matchingIndex(in: [background]))
    }

    func testWindowSelectionRejectsAmbiguityOrStaleMetadata() {
        let otherApp = ContextWindow(pid: 43, frame: focused.frame, title: focused.title)
        let renamed = ContextWindow(pid: 42, frame: focused.frame, title: "Other thread")
        let moved = ContextWindow(pid: 42, frame: focused.frame.offsetBy(dx: 5, dy: 0), title: focused.title)
        XCTAssertNil(focused.matchingIndex(in: [focused, focused]))
        XCTAssertNil(focused.matchingIndex(in: [focused, renamed]))
        XCTAssertNil(focused.matchingIndex(in: [renamed, moved, otherApp]))
        XCTAssertEqual(focused.matchingIndex(in: [otherApp, focused]), 1)
    }

    func testUntitledWindowRequiresUniqueGeometry() {
        let untitled = ContextWindow(pid: 42, frame: focused.frame, title: nil)
        XCTAssertEqual(untitled.matchingIndex(in: [untitled]), 0)
        XCTAssertNil(untitled.matchingIndex(in: [untitled, untitled]))
        XCTAssertNil(untitled.matchingIndex(in: [focused]))
    }

    func testKeepsProperNounsAndProductNames() {
        let terms = ScreenContextProvider.contextualStrings(
            from: "Hi Priya, can you review the SpeechAnalyzer rollout for Northwind?"
        )

        XCTAssertTrue(terms.contains("Priya"))
        XCTAssertTrue(terms.contains("SpeechAnalyzer"))
        XCTAssertTrue(terms.contains("Northwind"))
    }

    func testDropsOrdinaryWordsAndSentenceOpeners() {
        let terms = ScreenContextProvider.contextualStrings(
            from: "The quick brown fox. Thanks! Please reply when you can."
        )

        XCTAssertFalse(terms.contains("The"))
        XCTAssertFalse(terms.contains("Thanks"))
        XCTAssertFalse(terms.contains("Please"))
        XCTAssertFalse(terms.contains("quick"))
    }

    func testStripsPunctuationAndDeduplicates() {
        let terms = ScreenContextProvider.contextualStrings(
            from: "Kubernetes, Kubernetes; (Kubernetes) — Kubernetes"
        )

        XCTAssertEqual(terms, ["Kubernetes"])
    }

    func testKeepsIdentifiersContainingDigits() {
        let terms = ScreenContextProvider.contextualStrings(from: "ticket TKT1234567 and REF-2468")

        XCTAssertTrue(terms.contains("TKT1234567"))
        XCTAssertTrue(terms.contains("REF-2468"))
    }

    func testIgnoresShortTokens() {
        let terms = ScreenContextProvider.contextualStrings(from: "AB X Qq ZZZ")

        XCTAssertFalse(terms.contains("AB"))
        XCTAssertFalse(terms.contains("X"))
        XCTAssertTrue(terms.contains("ZZZ"))
    }

    func testCapsTheNumberOfTerms() {
        let text = (1...200).map { "Term\($0)" }.joined(separator: " ")
        let terms = ScreenContextProvider.contextualStrings(from: text)

        XCTAssertLessThanOrEqual(terms.count, 60)
        XCTAssertFalse(terms.isEmpty)
    }
}
