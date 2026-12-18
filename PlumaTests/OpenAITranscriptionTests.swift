import XCTest
@testable import Pluma

final class OpenAITranscriptionTests: XCTestCase {
    private func route(
        host: String = "speech.invalid", key: String = "fixture", savedAt: TimeInterval = 1
    ) throws -> OpenAITranscriptionRoute {
        let suite = "OpenAITranscriptionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Preferences.setCloudUseCustomEndpoint(true, to: defaults)
        Preferences.setCloudBaseURLString("https://\(host)/gateway/v1/", to: defaults)
        Preferences.setOpenAIKeySavedAt(Date(timeIntervalSince1970: savedAt), to: defaults)
        return try OpenAITranscriptionRoute(from: defaults, keyProvider: { key })
    }

    private func offlineSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TranscriptionStub.self]
        return URLSession(configuration: config)
    }

    @MainActor
    func testSocketAndFileRetryUseSameGatewayAndCredential() async throws {
        let session = offlineSession()
        defer { session.invalidateAndCancel() }
        let pinned = try route()
        let live = try pinned.realtimeRequest()
        XCTAssertEqual(live.url?.absoluteString, "wss://speech.invalid/gateway/v1/realtime?intent=transcription")
        XCTAssertEqual(live.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let text = try await OpenAIFileTranscriber.transcribe(
            wav: Data([0]), keywords: [], session: session, pinnedRoute: pinned, currentRoute: { pinned }
        )
        XCTAssertEqual(text, "Synthetic result")
    }

    @MainActor
    func testChangedRouteOrCredentialBlocksRetryBeforeUpload() async throws {
        let session = offlineSession()
        defer { session.invalidateAndCancel() }
        let pinned = try route(host: "blocked.invalid")
        let changedHost = try route(host: "other.invalid")
        let changedKey = try route(host: "blocked.invalid", key: "replacement")
        let resaved = try route(host: "blocked.invalid", savedAt: 2)
        let changes: [OpenAITranscriptionRoute.Provider] = [
            { changedHost }, { changedKey }, { resaved },
            { throw OpenAITranscriptionError.missingKey },
            { throw OpenAIEndpoint.InvalidAddress() }
        ]
        for change in changes {
            do {
                _ = try await OpenAIFileTranscriber.transcribe(
                    wav: Data([0]), keywords: [], session: session, pinnedRoute: pinned, currentRoute: change
                )
                XCTFail("Retried a recording after its destination or key changed")
            } catch OpenAITranscriptionError.routeChanged {}
        }
    }

    @MainActor
    func testRetryErrorDoesNotEchoResponseContent() async throws {
        let session = offlineSession()
        defer { session.invalidateAndCancel() }
        let pinned = try route(host: "failure.invalid")
        do {
            _ = try await OpenAIFileTranscriber.transcribe(
                wav: Data([0]), keywords: [], session: session, pinnedRoute: pinned, currentRoute: { pinned }
            )
            XCTFail("Accepted a failed transcription")
        } catch RewriteEngineError.modelUnavailable(let message) {
            XCTAssertTrue(message.contains("503"))
            XCTAssertFalse(message.contains("private fixture"))
        }
    }

    // Push-to-talk knows exactly where the turn ends, and the API treats a
    // missing turn_detection differently from an explicit null, so the null has
    // to survive serialization.
    func testSessionUpdateDisablesTurnDetectionExplicitly() throws {
        let data = OpenAITranscriptionEngine.sessionUpdateData(keywords: [])
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let session = try XCTUnwrap(json["session"] as? [String: Any])
        let audio = try XCTUnwrap(session["audio"] as? [String: Any])
        let input = try XCTUnwrap(audio["input"] as? [String: Any])

        XCTAssertEqual(session["type"] as? String, "transcription")
        XCTAssertTrue(input["turn_detection"] is NSNull)

        let format = try XCTUnwrap(input["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "audio/pcm")
        XCTAssertEqual(format["rate"] as? Int, 24_000)

        let transcription = try XCTUnwrap(input["transcription"] as? [String: Any])
        XCTAssertEqual(transcription["model"] as? String, "gpt-live-transcribe")
        XCTAssertNil(transcription["keywords"])
    }

    func testSessionUpdateCarriesKeywordsWhenPresent() throws {
        let data = OpenAITranscriptionEngine.sessionUpdateData(keywords: ["AcmeFlow", "RevTrack"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let session = try XCTUnwrap(json["session"] as? [String: Any])
        let audio = try XCTUnwrap(session["audio"] as? [String: Any])
        let input = try XCTUnwrap(audio["input"] as? [String: Any])
        let transcription = try XCTUnwrap(input["transcription"] as? [String: Any])

        XCTAssertEqual(transcription["keywords"] as? [String], ["AcmeFlow", "RevTrack"])
    }

    func testAudioIsAppendedAsBase64() throws {
        let samples = Data([0x01, 0x02, 0x03, 0x04])
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: OpenAITranscriptionEngine.appendData(samples: samples)
            ) as? [String: Any]
        )

        XCTAssertEqual(json["type"] as? String, "input_audio_buffer.append")
        XCTAssertEqual(json["audio"] as? String, samples.base64EncodedString())
    }

    // The API rejects the entire request over a stray angle bracket or line
    // break, and these terms come from OCR of arbitrary screen content.
    func testKeywordsAreStrippedOfCharactersTheAPIRejects() {
        let cleaned = PCM16Audio.sanitizedKeywords([
            "<Invoice>", "line\nbreak", "   ", "AcmeFlow"
        ])
        XCTAssertEqual(cleaned, ["Invoice", "line break", "AcmeFlow"])
    }

    func testWavHeaderDescribesTheSamplesItCarries() throws {
        let samples = Data(repeating: 0, count: 480)
        let wav = PCM16Audio.wav(from: samples)

        XCTAssertEqual(wav.count, 44 + samples.count)
        XCTAssertEqual(String(data: wav[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")

        let declaredSampleRate = wav[24..<28].withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self).littleEndian
        }
        XCTAssertEqual(declaredSampleRate, 24_000)

        let declaredDataSize = wav[40..<44].withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self).littleEndian
        }
        XCTAssertEqual(declaredDataSize, UInt32(samples.count))
    }

    func testMultipartBodyNamesTheFileModelAndEachKeyword() throws {
        let body = OpenAIFileTranscriber.multipartBody(
            boundary: "abc",
            wav: Data([0x00]),
            keywords: ["AcmeFlow", "RevTrack"]
        )
        let text = try XCTUnwrap(String(data: body, encoding: .isoLatin1))

        XCTAssertTrue(text.contains("name=\"model\""))
        XCTAssertTrue(text.contains("gpt-transcribe"))
        XCTAssertEqual(text.components(separatedBy: "name=\"keywords[]\"").count - 1, 2)
        XCTAssertTrue(text.contains("filename=\"dictation.wav\""))
        XCTAssertTrue(text.hasSuffix("--abc--\r\n"))
    }

    func testCleanupPayloadTurnsReasoningOff() throws {
        let payload = OpenAIChatEngine.payload(
            text: "hello there", directive: "tidy this", model: .luna
        )

        XCTAssertEqual(payload["model"] as? String, "gpt-5.6-luna")
        XCTAssertEqual((payload["reasoning"] as? [String: Any])?["effort"] as? String, "none")
        XCTAssertEqual(payload["store"] as? Bool, false)
    }
}

private final class TranscriptionStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, ["speech.invalid", "failure.invalid"].contains(url.host) else {
            XCTFail("Unexpected audio upload")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.path, "/gateway/v1/audio/transcriptions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let failed = url.host == "failure.invalid"
        let response = HTTPURLResponse(url: url, statusCode: failed ? 503 : 200, httpVersion: nil, headerFields: nil)!
        let body = failed ? #"{"error":{"message":"private fixture"}}"# : #"{"text":"Synthetic result"}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
