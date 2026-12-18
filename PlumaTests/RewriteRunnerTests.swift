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

    func testCloudResponseRejectsIncompleteOrDeclinedWorkEvenWithPreviewText() {
        let invalid = [
            #"{"status":"incomplete","output_text":"unfinished"}"#,
            #"{"status":"failed","output_text":"partial"}"#,
            #"{"status":"in_progress","output_text":"partial"}"#,
            #"{"output_text":"unconfirmed"}"#,
            #"{"status":"completed","incomplete_details":{"reason":"limit"},"output_text":"short"}"#,
            #"{"status":"completed","error":{"message":"failed"},"output_text":"bad"}"#,
            #"{"status":"completed","output_text":"I cannot help with that request."}"#,
            #"{"status":"completed","output_text":"partial","output":[{"type":"message","status":"incomplete"}]}"#,
            #"{"status":"completed","output_text":"text","output":[{"type":"message","content":[{"type":"refusal"}]}]}"#,
            #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"ok"},{"type":"output_text"}]}]}"#
        ]
        for json in invalid {
            XCTAssertThrowsError(try OpenAIChatEngine.validatedResponse(Data(json.utf8), original: "Full speech."), json)
        }
    }

    func testCloudCleanupKeepsUnchangedTranscriptAndRejectsMarkerAsDraft() throws {
        let marker = Data(#"{"status":"completed","output_text":"<unchanged/>"}"#.utf8)
        XCTAssertEqual(try OpenAIChatEngine.validatedResponse(marker, original: "Keep my words."), "Keep my words.")
        XCTAssertThrowsError(try OpenAIChatEngine.validatedResponse(marker, original: nil))
    }

    func testCloudCompletedResponseKeepsValidatedText() throws {
        let nested = Data("""
        {"status":"completed","error":null,"incomplete_details":null,"output":[
            {"type":"reasoning"},
            {"type":"message","status":"completed","content":[
                {"type":"output_text","text":"I have not approved these payments:"},
                {"type":"output_text","text":"\\n$500 and $900"}]}
        ]}
        """.utf8)
        XCTAssertEqual(try OpenAIChatEngine.validatedResponse(nested, original: "I have not aproved these payments:\n$500 and $900"),
                       "I have not approved these payments:\n$500 and $900")
        let flat = Data(#"{"status":"completed","output_text":"Thanks for the update."}"#.utf8)
        XCTAssertEqual(try OpenAIChatEngine.validatedResponse(flat, original: nil), "Thanks for the update.")
    }

    func testServiceTimeoutsLeaveHeadroomForAppKit() {
        XCTAssertLessThan(RewriteTimeouts.serviceRequest, RewriteTimeouts.service)
        XCTAssertLessThan(RewriteTimeouts.service, 30)
    }
}
