import Foundation
import XCTest
@testable import Pluma

private final class StubOllama: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let body: String
        if url.path == "/api/tags" {
            body = """
            {"models":[
              {"name":"local","size":42,"digest":"hash","details":{"format":"gguf"}},
              {"name":"remote","size":42,"digest":"hash","details":{"format":"gguf"},"remote_host":"cloud"},
              {"name":"large:cloud","size":42,"digest":"hash","details":{"format":"gguf"}},
              {"name":"unknown"}
            ]}
            """
        } else {
            body = #"{"message":{"role":"assistant","content":"revised"}}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class OllamaEngineTests: XCTestCase {
    private func engine() -> OllamaEngine {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubOllama.self]
        return OllamaEngine(configuration: config)
    }

    func testOriginAndPathPolicy() {
        for url in ["http://localhost:11434/api/chat", "http://127.0.0.1:80/api/tags",
                    "https://127.0.0.1:11434/api/chat", "http://127.0.0.1:11434/other",
                    "http://127.0.0.1:11434@other.invalid/api/chat"] {
            XCTAssertFalse(OllamaEngine.allows(URL(string: url)))
        }
    }

    func testOnlyLocalModelsAreOffered() async throws {
        let models = try await engine().availableModels()
        XCTAssertEqual(models, ["local"])
    }

    func testCompletionAndDraftAlsoRejectRemoteModels() async {
        do {
            _ = try await engine().complete("some words", model: "remote")
            XCTFail("Sent completion to a remote model")
        } catch {}
        do {
            _ = try await engine().draftReply(intent: "hello", conversation: nil, model: "unknown")
            XCTFail("Sent draft to an unverified model")
        } catch {}
    }

    func testRemoteOrMissingModelRejectedBeforeSendingText() async throws {
        for name in ["remote", "large:cloud", "unknown", "removed"] {
            do {
                _ = try await engine().rewrite("draft", directive: "edit", model: name)
                XCTFail("Unexpectedly sent text for \(name)")
            } catch is RewriteEngineError {}
        }
        let output = try await engine().rewrite("draft", directive: "edit", model: "local")
        XCTAssertEqual(output, "revised")
    }
}
