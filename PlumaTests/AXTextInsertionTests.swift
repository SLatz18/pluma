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
