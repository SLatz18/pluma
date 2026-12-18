import AVFoundation
import Foundation

enum OpenAITranscriptionError: LocalizedError {
    case missingKey
    case noAudioFormat
    case routeChanged

    var errorDescription: String? {
        switch self {
        case .missingKey: "Add your OpenAI API key in settings"
        case .noAudioFormat: "No compatible audio format for dictation"
        case .routeChanged: "The endpoint or key changed. Start dictation again."
        }
    }
}

// Streams microphone audio to OpenAI's realtime transcription socket for live
// text, while keeping every sample locally so the same utterance can be sent to
// the file endpoint if the socket produces nothing. Losing what the user said is
// never acceptable, and a dropped socket is the likeliest way for that to happen.
@MainActor
final class OpenAITranscriptionEngine: DictationTranscribing {
    nonisolated static let liveModel = "gpt-live-transcribe"

    private(set) var availability: TranscriptionAvailability = .checking {
        didSet {
            guard availability != oldValue else { return }
            onAvailabilityChange?(availability)
        }
    }

    var onAvailabilityChange: ((TranscriptionAvailability) -> Void)?
    var onVolatileText: ((String) -> Void)?

    private let session: URLSession
    private let currentRoute: OpenAITranscriptionRoute.Provider
    private var route: OpenAITranscriptionRoute?
    private var generation = 0
    private var socket: URLSessionWebSocketTask?
    private var capture: AudioCaptureSession?
    var inputLevel: Float { capture?.inputLevel ?? 0 }
    var inputID: String? { capture?.inputID }
    private var pumpTask: Task<Data, Error>?
    private var receiveTask: Task<Void, Never>?
    private var retryTask: Task<String, Error>?

    private var liveText = ""
    private var finalTranscript: String?
    private var keywords: [String] = []
    private var socketFailed = false

    // How long to wait for the final transcript after committing the turn. The
    // fallback covers anything slower, so this only needs to outlast a healthy
    // response.
    private static let completionTimeout: Duration = .seconds(10)

    init(
        session: URLSession = .shared,
        currentRoute: @escaping OpenAITranscriptionRoute.Provider = { try OpenAITranscriptionRoute() }
    ) {
        self.session = session
        self.currentRoute = currentRoute
    }

    func prepare() async {
        availability = OpenAIKey.isPresent
            ? .ready
            : .unsupported(OpenAITranscriptionError.missingKey.localizedDescription)
    }

    func start(contextStrings: @Sendable () async -> [String]) async throws {
        try Task.checkCancellation()
        reset()
        let turn = generation
        var started = false
        defer {
            if !started, generation == turn { reset() }
        }
        let route: OpenAITranscriptionRoute
        do {
            route = try currentRoute()
        } catch OpenAITranscriptionError.missingKey {
            availability = .unsupported(OpenAITranscriptionError.missingKey.localizedDescription)
            throw OpenAITranscriptionError.missingKey
        }
        guard let format = PCM16Audio.captureFormat else {
            throw OpenAITranscriptionError.noAudioFormat
        }

        self.route = route
        let request = try route.realtimeRequest()

        // The microphone opens before the socket is configured for the same
        // reason it opens before OCR runs: the stream buffers, so nothing spoken
        // in the first moments is lost to setup.
        let capture = AudioCaptureSession(targetFormat: format)
        self.capture = capture
        let stream = try capture.start()

        let socket = session.webSocketTask(with: request)
        socket.delegate = OpenAIEndpoint.NoRedirects.shared
        self.socket = socket
        socket.resume()
        startReceiving(from: socket, turn: turn)

        let terms = await contextStrings()
        try checkTurn(turn)
        keywords = PCM16Audio.sanitizedKeywords(terms)
        do {
            try await socket.send(.data(Self.sessionUpdateData(keywords: keywords)))
        } catch {
            try checkTurn(turn)
            markSocketFailed()
        }
        try checkTurn(turn)

        pumpTask = Task { [weak self] in
            var recorded = Data()
            for await audio in stream {
                guard let self, generation == turn, !Task.isCancelled else { throw CancellationError() }
                do {
                    try route.requireCurrent(currentRoute)
                } catch {
                    stopCapture()
                    closeSocket()
                    throw error
                }
                guard let samples = PCM16Audio.samples(from: audio.buffer) else { continue }
                recorded.append(samples)
                guard !socketFailed else { continue }
                do {
                    try await socket.send(.data(Self.appendData(samples: samples)))
                } catch {
                    guard generation == turn, !Task.isCancelled else { throw CancellationError() }
                    markSocketFailed()
                }
            }
            return recorded
        }
        started = true
    }

    func finish() async throws -> String {
        guard let route else { throw CancellationError() }
        let turn = generation
        defer {
            // An old finish may resume after cancellation and another start.
            if generation == turn { reset() }
        }
        stopCapture()
        try checkTurn(turn)
        let recordedSamples = try await pumpTask?.value ?? Data()
        try checkTurn(turn)
        pumpTask = nil

        if let socket, !socketFailed {
            do {
                try await socket.send(.data(Self.commitData()))
            } catch {
                try checkTurn(turn)
                markSocketFailed()
            }
            try await waitForFinalTranscript(turn: turn)
        }

        try checkTurn(turn)
        let transcript = finalTranscript.map(DictationTranscript.assemble) ?? ""
        closeSocket()
        guard transcript.isEmpty, !recordedSamples.isEmpty else { return transcript }
        let retry = Task { [keywords, session, currentRoute] in
            try Task.checkCancellation()
            return try await OpenAIFileTranscriber.transcribe(
                wav: PCM16Audio.wav(from: recordedSamples), keywords: keywords, session: session,
                pinnedRoute: route, currentRoute: currentRoute
            )
        }
        retryTask = retry
        let result = try await withTaskCancellationHandler {
            try await retry.value
        } onCancel: {
            retry.cancel()
        }
        try checkTurn(turn)
        return result
    }

    func cancel() async {
        reset()
    }

    private func checkTurn(_ turn: Int) throws {
        guard turn == generation, let route else { throw CancellationError() }
        try route.requireCurrent(currentRoute)
    }

    @discardableResult
    func stopCapture() -> Bool {
        guard let capture else { return false }
        self.capture = nil
        capture.stop()
        return true
    }

    private func reset() {
        generation &+= 1
        stopCapture()
        pumpTask?.cancel()
        pumpTask = nil
        retryTask?.cancel()
        retryTask = nil
        closeSocket()
        route = nil
        keywords = []
        liveText = ""
        finalTranscript = nil
        socketFailed = false
    }

    // MARK: - Socket

    private func startReceiving(from socket: URLSessionWebSocketTask, turn: Int) {
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await socket.receive()
                    guard self?.generation == turn, !Task.isCancelled else { return }
                    guard let text = Self.text(of: message) else { continue }
                    self?.handle(event: text)
                } catch {
                    guard self?.generation == turn, !Task.isCancelled else { return }
                    self?.markSocketFailed()
                    return
                }
            }
        }
    }

    private func handle(event json: String) {
        guard
            let data = json.data(using: .utf8),
            let event = try? JSONDecoder().decode(RealtimeEvent.self, from: data)
        else { return }

        switch event.type {
        case "conversation.item.input_audio_transcription.delta":
            guard let delta = event.delta else { return }
            liveText += delta
            onVolatileText?(DictationTranscript.assemble(liveText))
        case "conversation.item.input_audio_transcription.completed":
            finalTranscript = event.transcript
        case "error", "conversation.item.input_audio_transcription.failed":
            markSocketFailed()
        default:
            break
        }
    }

    private func markSocketFailed() {
        guard !socketFailed else { return }
        socketFailed = true
        DebugLog.log("realtime transcription failed", at: .quiet)
    }

    // Polled rather than continuation-based on purpose: the socket can finish,
    // fail, or say nothing at all, and a 50ms poll cannot leak or double-resume
    // the way three racing paths into one continuation can.
    private func waitForFinalTranscript(turn: Int) async throws {
        let deadline = ContinuousClock.Instant.now + Self.completionTimeout
        while finalTranscript == nil, !socketFailed, ContinuousClock.Instant.now < deadline {
            try checkTurn(turn)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func closeSocket() {
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    // MARK: - Payloads

    // turn_detection is explicitly null, not omitted: push-to-talk already knows
    // exactly where the turn ends, so letting a voice-activity detector guess
    // would cut sentences off mid-thought.
    nonisolated static func sessionUpdatePayload(keywords: [String]) -> [String: Any] {
        var transcription: [String: Any] = [
            "model": liveModel,
            "delay": "low"
        ]
        if !keywords.isEmpty {
            transcription["keywords"] = keywords
        }

        return [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": Int(PCM16Audio.sampleRate)],
                        "transcription": transcription,
                        "turn_detection": NSNull()
                    ]
                ]
            ]
        ]
    }

    nonisolated static func sessionUpdateData(keywords: [String]) -> Data {
        (try? JSONSerialization.data(withJSONObject: sessionUpdatePayload(keywords: keywords)))
            ?? Data()
    }

    nonisolated static func appendData(samples: Data) -> Data {
        (try? JSONSerialization.data(
            withJSONObject: [
                "type": "input_audio_buffer.append",
                "audio": samples.base64EncodedString()
            ]
        )) ?? Data()
    }

    nonisolated static func commitData() -> Data {
        (try? JSONSerialization.data(withJSONObject: ["type": "input_audio_buffer.commit"]))
            ?? Data()
    }

    nonisolated private static func text(of message: URLSessionWebSocketTask.Message) -> String? {
        switch message {
        case .string(let text): text
        case .data(let data): String(data: data, encoding: .utf8)
        @unknown default: nil
        }
    }

    private struct RealtimeEvent: Decodable {
        let type: String
        let delta: String?
        let transcript: String?
    }

}
