import XCTest
@testable import Pluma

final class RewriteRunnerTests: XCTestCase {
    func testWrappedUnchangedMarkerPreservesOriginal() throws {
        let source = "Leave this intact."
        for output in ["\"<unchanged/>\"", "<source><unchanged/></source>", "Here is the edit:\n<unchanged/>"] {
            XCTAssertEqual(try RewriteRunner.validatedOutput(output, original: source), source)
        }
    }

    func testWriterQuotesSurviveAnEditButModelQuotesDoNot() throws {
        for (original, revised) in [("“good mornin”", "“Good morning.”"), ("\"hello\"", "\"Hello.\"")] {
            let result = try RewriteRunner.validatedOutput(revised, original: original)
            XCTAssertEqual(result, revised)
            let envelope = try XCTUnwrap(TextEnvelope("\t\(original)\n"))
            XCTAssertEqual(try envelope.replacingBody(with: result), "\t\(revised)\n")
        }
        XCTAssertEqual(try RewriteRunner.validatedOutput("“Hello.”", original: "hello"), "Hello.")
    }

    func testQuotedSourceDoesNotLetARefusalThrough() throws {
        XCTAssertThrowsError(try RewriteRunner.validatedOutput(
            "“I'm sorry, but I cannot assist with that request.”", original: "“Hello!”"
        ))
    }

    func testPreambleShapedHeadingFromOriginalSurvivesTheEdit() throws {
        let source = "Here is the plan:\n\nwe ship tuesday"
        let revised = "Here is the plan:\n\nWe ship Tuesday."
        let output = try RewriteRunner.validatedOutput("Here is the edited text:\n\(revised)", original: source)
        XCTAssertEqual(output, revised)
        let envelope = try XCTUnwrap(TextEnvelope(source))
        XCTAssertEqual(try envelope.replacingBody(with: output), revised)
    }

    func testRevisedHeadingsAreNotModelIntroductions() throws {
        for (source, revised) in [
            ("I have not aproved these payments:\n$500 and $900", "I have not approved these payments:\n$500 and $900"),
            ("Here are the itms for review:\nA, B, and C", "Here are the items for review:\nA, B, and C"),
            ("Oklaoma:\nTwo locations", "Oklahoma:\nTwo locations"),
            ("Here is my draft:\nThe due date is Aprl 1.", "Here is my draft:\nThe due date is April 1.")
        ] {
            for response in [revised, "Here is the edited text:\n\(revised)"] {
                let result = try RewriteRunner.validatedOutput(response, original: source)
                let envelope = try XCTUnwrap(TextEnvelope(source))
                XCTAssertEqual(try envelope.replacingBody(with: result), revised)
            }
        }
    }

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
