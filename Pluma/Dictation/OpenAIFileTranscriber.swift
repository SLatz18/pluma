import Foundation

/// An utterance has exactly one destination and credential. Resolve the URL
/// once so a settings change cannot redirect the retry between check and send.
struct OpenAITranscriptionRoute: Equatable, Sendable {
    typealias Provider = @Sendable () throws -> Self

    private let base: URL
    private let isCustom: Bool
    private let key: String
    private let savedAt: Date?

    init(from defaults: UserDefaults = .standard, keyProvider: () -> String? = { OpenAIKey.current }) throws {
        base = try OpenAIEndpoint.baseURL(from: defaults)
        isCustom = Preferences.cloudUseCustomEndpoint(from: defaults)
        savedAt = Preferences.openAIKeySavedAt(from: defaults)
        guard let key = keyProvider(), !key.isEmpty else { throw OpenAITranscriptionError.missingKey }
        self.key = key
    }

    func requireCurrent(_ current: Provider) throws {
        try Task.checkCancellation()
        guard (try? current()) == self else { throw OpenAITranscriptionError.routeChanged }
    }

    func realtimeRequest() throws -> URLRequest {
        let url = try OpenAIEndpoint.websocketURL("realtime?intent=transcription", base: base)
        var request = authorizedRequest(url)
        request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
        return request
    }

    func fileRequest() -> URLRequest {
        authorizedRequest(base.appendingPathComponent("audio/transcriptions"))
    }

    private func authorizedRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }
}

// The file endpoint, used both as the realtime socket's safety net and by the
// comparison, where two transcribers have to be given byte-identical audio.
enum OpenAIFileTranscriber {
    static let model = "gpt-transcribe"

    static func transcribe(
        wav: Data,
        keywords: [String],
        session: URLSession = .shared,
        pinnedRoute: OpenAITranscriptionRoute? = nil,
        currentRoute: OpenAITranscriptionRoute.Provider = { try OpenAITranscriptionRoute() }
    ) async throws -> String {
        try Task.checkCancellation()
        let route = try pinnedRoute ?? currentRoute()
        let boundary = "rewrite-\(UUID().uuidString)"
        var request = route.fileRequest()
        request.timeoutInterval = RewriteTimeouts.serviceRequest
        request.httpMethod = "POST"
        request.setValue(
            "multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = multipartBody(boundary: boundary, wav: wav, keywords: keywords)

        try route.requireCurrent(currentRoute)
        let (data, response) = try await session.data(for: request, delegate: OpenAIEndpoint.NoRedirects.shared)
        try route.requireCurrent(currentRoute)
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw RewriteEngineError.invalidResponse
        }
        guard http.statusCode == 200 else {
            DebugLog.log("openai transcription failed: HTTP \(http.statusCode)", at: .quiet)
            throw RewriteEngineError.modelUnavailable(
                "The transcription endpoint returned HTTP \(http.statusCode)."
            )
        }
        let decoded = try JSONDecoder().decode(Reply.self, from: data)
        return DictationTranscript.assemble(decoded.text)
    }

    static func multipartBody(boundary: String, wav: Data, keywords: [String]) -> Data {
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        appendField("model", model)
        for keyword in keywords {
            appendField("keywords[]", keyword)
        }

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(
            Data(
                "Content-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n".utf8
            )
        )
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    private struct Reply: Decodable {
        let text: String
    }
}
