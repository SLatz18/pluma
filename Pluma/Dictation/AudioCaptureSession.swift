import AVFoundation
import os

// AVAudioPCMBuffer predates Sendable and isn't marked, but each buffer here is
// freshly converted, handed off once, and never touched again by the producer.
struct CapturedAudio: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

enum AudioCaptureError: LocalizedError {
    case noInputDevice
    case configurationFailed

    var errorDescription: String? {
        switch self {
        case .noInputDevice: "No microphone is available"
        case .configurationFailed: "The microphone could not be started"
        }
    }
}

// AVAudioEngine's installTap never fires for Bluetooth input devices on
// macOS 26, so capture runs through AVCaptureSession instead. The cost is
// converting each CMSampleBuffer into the format the analyzer asked for.
final class AudioCaptureSession: NSObject, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let captureQueue = DispatchQueue(label: "com.scottlatz.Pluma.audio-capture")
    private let targetFormat: AVAudioFormat

    // Publish one level from the existing audio buffer. The view never
    // receives samples or opens its own microphone.
    private let meter = OSAllocatedUnfairLock(initialState: Float.zero)
    var inputLevel: Float { meter.withLock { $0 } }

    static func level(of buffer: AVAudioPCMBuffer) -> Float {
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        var energy: Float = 0
        let step = buffer.stride
        if let data = buffer.floatChannelData?[0] {
            for i in 0..<n {
                let sample = data[i * step]
                energy += sample * sample
            }
        } else if let data = buffer.int16ChannelData?[0] {
            for i in 0..<n {
                let sample = Float(data[i * step]) / 32768
                energy += sample * sample
            }
        } else if let data = buffer.int32ChannelData?[0] {
            for i in 0..<n {
                let sample = Float(data[i * step]) / 2147483648
                energy += sample * sample
            }
        }
        guard energy.isFinite, energy > 0 else { return 0 }
        return min(1, max(0, (10 * log10f(energy / Float(n)) + 55) / 45))
    }

    // Everything below is touched only on captureQueue.
    private var continuation: AsyncStream<CapturedAudio>.Continuation?
    private var converter: AVAudioConverter?
    private var converterSourceFormat: AVAudioFormat?

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
        super.init()
    }

    private var currentDevice: AVCaptureDevice?
    private let route = OSAllocatedUnfairLock<String?>(initialState: nil)
    var inputID: String? { route.withLock { $0 } }

    func start() throws -> AsyncStream<CapturedAudio> {
        let (stream, continuation) = AsyncStream.makeStream(of: CapturedAudio.self)
        try captureQueue.sync {
            let candidates = MicrophoneSelection.candidates()
            guard !candidates.isEmpty else { throw AudioCaptureError.noInputDevice }
            output.setSampleBufferDelegate(self, queue: captureQueue)
            guard configureFirstAvailable(candidates) else { throw AudioCaptureError.configurationFailed }
            self.continuation = continuation
        }
        captureQueue.async { [self] in
            guard self.continuation != nil else { return }
            session.startRunning()
            scheduleRouteCheck()
        }
        return stream
    }

    // Opening a device is a better signal than discovery alone. A headset
    // can still be listed while its audio link is shutting down.
    static func firstUsable<T>(_ candidates: [T], open: (T) -> Bool) -> T? {
        candidates.first(where: open)
    }

    private func configureFirstAvailable(_ devices: [AVCaptureDevice]) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for input in session.inputs { session.removeInput(input) }
        currentDevice = Self.firstUsable(devices) { device in
            guard let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return false }
            session.addInput(input)
            if !session.outputs.contains(output) {
                guard session.canAddOutput(output) else {
                    session.removeInput(input)
                    return false
                }
                session.addOutput(output)
            }
            return true
        }
        converter = nil
        converterSourceFormat = nil
        let id = currentDevice?.uniqueID
        route.withLock { $0 = id }
        meter.withLock { $0 = 0 }
        return currentDevice != nil
    }

    // A pause, a muted microphone or a slow start must not trigger a
    // different microphone. Only move when the input becomes unavailable.
    static func shouldRecover(connected: Bool, suspended: Bool) -> Bool {
        !connected || suspended
    }

    private func scheduleRouteCheck() {
        captureQueue.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
            guard let self, self.continuation != nil else { return }
            defer { self.scheduleRouteCheck() }
            guard Self.shouldRecover(connected: self.currentDevice?.isConnected == true,
                                     suspended: self.currentDevice?.isSuspended == true) else { return }
            self.meter.withLock { $0 = 0 }
            self.route.withLock { $0 = nil }
            let replacements = MicrophoneSelection.candidates()
            guard !replacements.isEmpty else { return }
            if self.session.isRunning { self.session.stopRunning() }
            guard self.configureFirstAvailable(replacements) else { return }
            self.session.startRunning()
            DebugLog.log("dictation switched to a replacement input", at: .quiet)
        }
    }

    // The whole teardown runs on the capture queue holding a *strong* reference,
    // and both details are load-bearing. Callers release this session on the line
    // after stop(), so a `[weak self]` hop finds nothing to do and never finishes
    // the stream — and an audio stream that never ends leaves the analyzer
    // waiting for an end of input that never arrives, with dictation's HUD stuck
    // and nothing inserted. Queueing also orders the teardown behind the start:
    // AVCaptureSession throws if startRunning lands between beginConfiguration
    // and commitConfiguration.
    func stop() {
        captureQueue.async { [self] in
            continuation?.finish()
            continuation = nil
            currentDevice = nil
            route.withLock { $0 = nil }
            meter.withLock { $0 = 0 }
            session.stopRunning()
            session.beginConfiguration()
            for input in session.inputs {
                session.removeInput(input)
            }
            if session.outputs.contains(output) {
                session.removeOutput(output)
            }
            session.commitConfiguration()
        }
    }
}

extension AudioCaptureSession: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let continuation else { return }
        guard let source = Self.pcmBuffer(from: sampleBuffer) else { return }

        guard let converted = convert(source) else { return }
        let level = Self.level(of: converted)
        meter.withLock { $0 = level }
        continuation.yield(CapturedAudio(buffer: converted))
    }

    private func convert(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if source.format == targetFormat { return source }

        if converterSourceFormat != source.format {
            converter = AVAudioConverter(from: source.format, to: targetFormat)
            converterSourceFormat = source.format
        }
        guard let converter else { return nil }

        let ratio = targetFormat.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 1_024
        guard
            let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity)
        else { return nil }

        var error: NSError?
        // convert() runs this block synchronously before returning, so sharing
        // this state with the @Sendable block never actually crosses threads.
        nonisolated(unsafe) var consumed = false
        nonisolated(unsafe) let input = source
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return input
        }

        switch status {
        case .haveData, .inputRanDry:
            return output.frameLength > 0 ? output : nil
        case .endOfStream:
            return nil
        case .error:
            DebugLog.log("audio convert failed: \(error?.localizedDescription ?? "unknown")", at: .quiet)
            return nil
        @unknown default:
            return nil
        }
    }

    private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard
            let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
            let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(
                formatDescription
            ),
            let format = AVAudioFormat(streamDescription: streamDescription)
        else { return nil }

        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard
            frameCount > 0,
            let buffer = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)
            )
        else { return nil }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: buffer.mutableAudioBufferList
        )
        guard status == noErr else { return nil }
        return buffer
    }
}
