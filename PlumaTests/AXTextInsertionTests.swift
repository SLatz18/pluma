import AppKit
import CoreFoundation
import XCTest
@testable import Pluma

final class AXTextInsertionTests: XCTestCase {
    @MainActor
    func testFallbackSkipsSelectionMovedDuringVerification() async {
        var matches = true
        let inserted = await AXTextInsertion.finishInsertion(
            wrote: true, confirm: { matches = false; return false },
            stillFocused: { true }, selectionMatches: { matches },
            pasteFallback: { XCTFail("A moved selection must not receive a paste"); return true }
        )
        XCTAssertFalse(inserted)
    }

    @MainActor
    func testFallbackPastesExactlyOnceOnlyWhenAXDidNotInsert() async {
        for (wrote, verified) in [(true, true), (true, false), (false, false)] {
            var pastes = 0
            let inserted = await AXTextInsertion.finishInsertion(
                wrote: wrote, confirm: { verified },
                stillFocused: { true }, selectionMatches: { true },
                pasteFallback: { pastes += 1; return true }
            )
            XCTAssertTrue(inserted)
            XCTAssertEqual(pastes, verified ? 0 : 1)
        }
    }

    func testRexDragFindsOnlyTheHighlightedPromptInEitherDirection() {
        let value = "old output\n› make this clearer 👋\n  status"
        let selected = (value as NSString).range(of: "make this clearer 👋")
        let a = selected.location
        let b = a + selected.length
        for (start, end) in [(a, b), (b, a)] {
            let range = RexDrag.range(start: start, end: end)
            XCTAssertEqual(range.flatMap { AXTextInsertion.currentText(in: value, range: $0) }, "make this clearer 👋")
        }
        XCTAssertNil(RexDrag.range(start: a, end: a))
        XCTAssertNil(RexDrag.range(start: -1, end: a))
    }

    func testRexHitTestResolvesTheNearestCellEdgeAndRejectsOtherRows() {
        let rect = CGRect(x: 140, y: 50, width: 8, height: 17)
        let emoji = CFRange(location: 23, length: 2)
        XCTAssertEqual(RexDrag.boundary(at: CGPoint(x: 141, y: 60), cell: emoji, bounds: rect), 23)
        XCTAssertEqual(RexDrag.boundary(at: CGPoint(x: 147, y: 60), cell: emoji, bounds: rect), 25)
        XCTAssertNil(RexDrag.boundary(at: CGPoint(x: 147, y: 84), cell: emoji, bounds: rect))
        XCTAssertNil(RexDrag.boundary(at: CGPoint(x: 70, y: 60), cell: emoji, bounds: rect))
        // Blank space past the visible line maps to the insertion point in Rex.
        XCTAssertEqual(RexDrag.boundary(at: CGPoint(x: 187, y: 60),
                                        cell: CFRange(location: 25, length: 0), bounds: rect), 25)
    }

    func testCurrentTextReadsUTF16Range() {
        let value = "Hello 👋 world"
        let location = ("Hello " as NSString).length
        let length = ("👋" as NSString).length

        XCTAssertEqual(
            AXTextInsertion.currentText(
                in: value,
                range: CFRange(location: location, length: length)
            ),
            "👋"
        )
    }

    func testCurrentTextRejectsOutOfBoundsRange() {
        XCTAssertNil(
            AXTextInsertion.currentText(
                in: "short",
                range: CFRange(location: 4, length: 10)
            )
        )
    }
}
