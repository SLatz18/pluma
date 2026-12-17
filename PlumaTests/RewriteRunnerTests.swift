import XCTest
@testable import Pluma

final class RewriteRunnerTests: XCTestCase {
    func testRefusalIsNotAnEdit() {
        XCTAssertThrowsError(try RewriteRunner.validatedOutput("I'm sorry, but I can't assist with that request."))
    }

    func testUnchangedOriginalMayContainRefusalLanguage() throws {
        let source = "I'm sorry, but I cannot attend."
        XCTAssertEqual(try RewriteRunner.validatedOutput(source, original: source), source)
        XCTAssertEqual(try RewriteRunner.validatedOutput("<unchanged/>", original: source), source)
    }

    func testValidatedOutputTrimsModelWhitespace() throws {
        let output = try RewriteRunner.validatedOutput("  Revised sentence.\n")

        XCTAssertEqual(output, "Revised sentence.")
    }

    func testValidatedOutputRejectsBlankText() {
        XCTAssertThrowsError(try RewriteRunner.validatedOutput(" \n\t ")) { error in
            guard case RewriteEngineError.invalidResponse = error else {
                return XCTFail("Expected invalidResponse, got \(error)")
            }
        }
    }

    func testServiceTimeoutsLeaveHeadroomForAppKit() {
        XCTAssertLessThan(RewriteTimeouts.serviceRequest, RewriteTimeouts.service)
        XCTAssertLessThan(RewriteTimeouts.service, 30)
    }
}
