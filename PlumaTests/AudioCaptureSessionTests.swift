import AVFoundation
import XCTest

@testable import Pluma

final class AudioCaptureSessionTests: XCTestCase {
    // The regression this guards: stop() used to finish the audio stream from a
    // queue hop that captured self weakly, while both transcription engines
    // release the session on the very next line. The finish was skipped, the
    // stream stayed open, and the analyzer waited for an end of input that never
    // arrived — dictation's HUD stuck on "Transcribing…" with no text inserted.
    // Real capture hardware is required, not incidental: stop() queues its
    // teardown behind startRunning on the capture queue, so the continuation is
    // only finished once the device actually goes live. A headless runner has no
    // microphone and no TCC grant, startRunning never comes up, and the test
    // would fail for the environment rather than for the regression. Skip there
    // and let this run on a developer Mac, which is where it caught the bug.
    func testStopEndsTheStreamEvenWhenTheSessionIsReleasedImmediately() async throws {
        try XCTSkipIf(
            MicrophoneSelection.captureDevice() == nil,
            "No audio capture device in this environment"
        )
        try XCTSkipUnless(
            AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            "Microphone access is not authorized in this environment"
        )

        let format = try XCTUnwrap(
            AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
        )
        var session: AudioCaptureSession? = AudioCaptureSession(targetFormat: format)

        let stream: AsyncStream<CapturedAudio>
        do {
            stream = try XCTUnwrap(session).start()
        } catch {
            throw XCTSkip("No usable microphone in this environment: \(error)")
        }

        session?.stop()
        session = nil

        let drained = await Self.drains(stream, within: .seconds(3))
        XCTAssertTrue(
            drained,
            "stop() must end the audio stream so the analyzer sees end of input"
        )
    }

    // Cancelling the group unblocks the drain, so a regression fails the test
    // instead of hanging the suite.
    private static func drains(
        _ stream: AsyncStream<CapturedAudio>,
        within timeout: Duration
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in stream {}
                return true
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let drained = await group.next() ?? false
            group.cancelAll()
            return drained
        }
    }
}

@MainActor
final class SpeechStartupCancellationTests: XCTestCase {
    // A synthetic format stands in for a delayed SpeechAnalyzer result. Never
    // call prepare(), start(), microphone discovery or Speech in these tests.
    func testCancelDuringFormatLookupCannotOpenTheMicrophone() async throws {
        let engine = SpeechTranscriptionEngine()
        do {
            _ = try await engine.beginCapture {
                await engine.cancel()
                return 16_000
            }
            XCTFail("A cancelled lookup returned a usable format")
        } catch is CancellationError {}
    }

    func testFirstLookupCannotResumeIntoANewSession() async throws {
        let engine = SpeechTranscriptionEngine()
        var opened: [Int] = []
        do {
            let (_, old) = try await engine.beginCapture {
                await engine.cancel()
                if let (_, current) = try? await engine.beginCapture(resolve: { 48_000 }) {
                    opened.append(current)
                }
                return 16_000
            }
            opened.append(old)
        } catch is CancellationError {}
        XCTAssertEqual(opened, [48_000])
    }

    func testCancelledStartCannotOpenCaptureBeforeEngineTeardown() async throws {
        let engine = SpeechTranscriptionEngine()
        let start = Task {
            try await engine.beginCapture {
                withUnsafeCurrentTask { $0?.cancel() }
                return 16_000
            }
        }
        do {
            _ = try await start.value
            XCTFail("The cancelled startup task reopened capture")
        } catch is CancellationError {}
    }
}
