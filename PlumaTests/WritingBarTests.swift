import AppKit
import AVFoundation
import XCTest
@testable import Pluma

final class WritingBarTests: XCTestCase {
    @MainActor
    func testPopupContainsTheSuggestionAndShortcutsWithoutASecondWindow() throws {
        guard let screen = NSScreen.screens.first else { throw XCTSkip("Display required") }
        let previous = Set(NSApp.windows.map(ObjectIdentifier.init))
        let overlay = SuggestionOverlayController()
        defer { overlay.hide() }
        let anchor = CGPoint(x: screen.frame.midX, y: screen.frame.height / 2)
        for text in [" selection.", "after the meeting", "a much longer suggestion that should wrap and keep every button easy to read"] {
            overlay.show(.suggestion(text: text, anchor: anchor), from: .autocomplete, withShortcuts: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let windows = NSApp.windows.filter { !previous.contains(ObjectIdentifier($0)) && $0.isVisible }
            XCTAssertEqual(windows.count, 1)
            let bar = try XCTUnwrap(windows.compactMap { $0.contentView as? WritingBarView }.first)
            XCTAssertTrue(bar.accessibilityLabel()?.contains(text.trimmingCharacters(in: .whitespaces)) == true)
            XCTAssertGreaterThan(bar.bounds.width, 256)
            let buttons = bar.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
            XCTAssertEqual(buttons.count, 3)
            for button in buttons {
                XCTAssertTrue(bar.bounds.contains(button.frame))
                XCTAssertFalse(button.acceptsFirstResponder)
            }
            let bitmap = try XCTUnwrap(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
            bar.cacheDisplay(in: bar.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let image = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            image.name = "Popup " + String(text.count)
            image.lifetime = .keepAlways
            add(image)
            XCTAssertFalse(buttons[0].frame.intersects(buttons[1].frame))
            XCTAssertFalse(buttons[1].frame.intersects(buttons[2].frame))
        }
    }

    func testBottomBarStaysOnActiveDisplayAndAvoidsTerminalPrompt() {
        let visible = CGRect(x: -1440, y: 30, width: 1440, height: 850)
        let size = CGSize(width: 256, height: 42)
        let baseline = WritingBar.frame(size: size, visible: visible, avoiding: CGPoint(x: -1100, y: 560))
        XCTAssertEqual(baseline.midX, visible.midX)
        XCTAssertEqual(baseline.minY, visible.minY + 18)
        let caret = CGPoint(x: -720, y: 55)
        let shifted = WritingBar.frame(size: size, visible: visible, avoiding: caret)
        XCTAssertTrue(visible.contains(shifted))
        XCTAssertGreaterThan(shifted.minY, caret.y + 18)
    }

    @MainActor
    func testButtonsDispatchExactlyOneActionAndNeverTakeFocus() {
        let view = WritingBarView(frame: .zero)
        var actions: [WritingBar.Action] = []
        view.configure(.completion) { actions.append($0) }
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        let buttons = view.subviews.compactMap { $0 as? NSButton }
        for button in buttons {
            XCTAssertFalse(button.acceptsFirstResponder)
            XCTAssertTrue(view.bounds.contains(button.frame))
            button.performClick(nil)
        }
        XCTAssertEqual(actions, [.word, .all, .dismiss])
        view.configure(.listening) { actions.append($0) }
        XCTAssertEqual(buttons.filter { !$0.isHidden }.count, 1)
        view.configure(.notice(symbol: "mic", message: "Transcribing…", tone: .accent)) { _ in XCTFail() }
        XCTAssertTrue(buttons.allSatisfy(\.isHidden))
    }

    @MainActor
    func testListeningOwnsTheBarUntilReleaseAndCancelsOlderOffers() {
        let overlay = SuggestionOverlayController()
        overlay.statusPlacement = { .bottom }
        let anchor = CGPoint(x: 100, y: 110)
        overlay.showThinking(at: anchor)
        XCTAssertEqual(overlay.barMode, .thinking)
        overlay.show(.ghost(text: " done", caret: CaretGeometry(
            rect: CGRect(x: 100, y: 100, width: 1, height: 15), source: .exactCaret
        ), style: .suggestion, fieldFrame: nil), from: .autocomplete)
        XCTAssertEqual(overlay.barMode, .completion)
        overlay.show(.dictation(transcript: "", anchor: anchor), from: .dictation)
        overlay.hide(from: .autocomplete)
        overlay.showThinking(at: anchor)
        XCTAssertEqual(overlay.barMode, .listening)
        overlay.show(.status(systemImage: "waveform", message: "Transcribing…", tone: .accent,
                             anchor: anchor), from: .dictation)
        XCTAssertEqual(overlay.barMode, .notice(symbol: "waveform", message: "Transcribing…", tone: .accent))
        overlay.hide()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        XCTAssertFalse(overlay.isVisible)
        XCTAssertNil(overlay.barMode)
    }

    @MainActor
    func testBarAndCaretAppearTogetherAndLeaveOnDismiss() async throws {
        guard let screen = NSScreen.screens.first else { throw XCTSkip("Display required") }
        let overlay = SuggestionOverlayController()
        let caret = CaretGeometry(
            rect: CGRect(x: screen.frame.midX, y: screen.frame.height / 2, width: 1, height: 18),
            source: .exactCaret
        )
        let previous = Set(NSApp.windows.map(ObjectIdentifier.init))
        var dismissed = false
        overlay.onCompletionAction = { [weak overlay] action in
            guard action == .dismiss else { return }
            dismissed = true
            overlay?.hide(from: .autocomplete)
        }
        defer { overlay.hide() }
        overlay.show(.ghost(text: " after the meeting", caret: caret, style: .suggestion,
                            fieldFrame: nil), from: .autocomplete)
        await drainPresentationQueue()
        let windows = NSApp.windows.filter { !previous.contains(ObjectIdentifier($0)) && $0.isVisible }
        let bar = try XCTUnwrap(windows.first { $0.contentView is WritingBarView })
        let ghost = try XCTUnwrap(windows.first { $0.contentView is GhostTextView })
        XCTAssertFalse(bar.canBecomeKey)
        XCTAssertTrue(ghost.ignoresMouseEvents)
        XCTAssertFalse(bar.ignoresMouseEvents)
        XCTAssertTrue(screen.visibleFrame.contains(bar.frame))
        XCTAssertEqual(bar.frame.midX, screen.visibleFrame.midX, accuracy: 1)
        XCTAssertFalse(bar.frame.intersects(ghost.frame))
        let close = try XCTUnwrap(bar.contentView?.subviews.compactMap { $0 as? NSButton }.last)
        close.performClick(nil)
        XCTAssertTrue(dismissed)
        await drainPresentationQueue()
        XCTAssertNil(overlay.owner)
        XCTAssertFalse(bar.isVisible)
        XCTAssertFalse(ghost.isVisible, "The dismissed suggestion should leave with its controls")
    }

    @MainActor
    func testQueuedDismissalDoesNotRemoveANewerOffer() async throws {
        guard let screen = NSScreen.screens.first else { throw XCTSkip("Display required") }
        let overlay = SuggestionOverlayController()
        let caret = CaretGeometry(
            rect: CGRect(x: screen.frame.midX, y: screen.frame.height / 2, width: 1, height: 18),
            source: .exactCaret
        )
        overlay.show(.ghost(text: " first", caret: caret, style: .suggestion, fieldFrame: nil),
                     from: .autocomplete)
        await drainPresentationQueue()
        overlay.hide(from: .autocomplete)
        overlay.show(.ghost(text: " next", caret: caret, style: .suggestion, fieldFrame: nil),
                     from: .autocomplete)
        await drainPresentationQueue()
        XCTAssertEqual(overlay.owner, .autocomplete)
        XCTAssertTrue(overlay.isVisible)
        XCTAssertEqual(overlay.barMode, .completion)
        overlay.hide()
        await drainPresentationQueue()
        XCTAssertFalse(overlay.isVisible)
    }

    /// Presentation and dismissal both enqueue work on the main queue.
    @MainActor
    private func drainPresentationQueue() async {
        await withCheckedContinuation { done in
            DispatchQueue.main.async { done.resume() }
        }
    }

    @MainActor
    func testMeterShowsRealLevelsAndClearsForNextSession() throws {
        let view = WritingBarView(frame: .zero)
        for type in [AVAudioCommonFormat.pcmFormatInt16, .pcmFormatFloat32] {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: type, sampleRate: 16000,
                                                     channels: 1, interleaved: false))
            let audio = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128))
            audio.frameLength = 128
            audio.int16ChannelData?[0].initialize(repeating: 0, count: 128)
            audio.floatChannelData?[0].initialize(repeating: 0, count: 128)
            XCTAssertEqual(AudioCaptureSession.level(of: audio), 0)
            audio.int16ChannelData?[0].update(repeating: 8192, count: 128)
            audio.floatChannelData?[0].update(repeating: 0.25, count: 128)
            let level = AudioCaptureSession.level(of: audio)
            XCTAssertGreaterThan(level, 0.9)
            view.updateMeter(level: level, seconds: 67)
            XCTAssertEqual(view.elapsed, "1:07")
            XCTAssertGreaterThan(view.samples.last ?? 0, 0.9)
            view.resetMeter()
            XCTAssertEqual(view.elapsed, "0:00")
            XCTAssertTrue(view.samples.allSatisfy { $0 == 0 })
        }
    }

    func testFailedInputFallsThroughInOrderIncludingStaleSystemDefault() {
        let devices = ["internal", "headset", "dock"]
        let order = MicrophoneSelection.orderedIDs(preferred: "headset", available: devices, systemID: "dock")
        XCTAssertEqual(order, ["headset", "dock", "internal"])
        var attempts = [String]()
        let used = AudioCaptureSession.firstUsable(order) { id in
            attempts.append(id)
            return id == "dock"
        }
        XCTAssertEqual(used, "dock")
        XCTAssertEqual(attempts, ["headset", "dock"])
        XCTAssertEqual(MicrophoneSelection.orderedIDs(preferred: "headset", available: ["internal"],
                                                      systemID: "headset"), ["internal"])
        XCTAssertNil(AudioCaptureSession.firstUsable(devices) { _ in false })
    }

    func testReconnectingPreferredMicWaitsUntilNextRecording() {
        let headset = MicrophoneSelection.Option(id: "headset", name: "Headset")
        let laptop = MicrophoneSelection.Option(id: "laptop", name: "Laptop")
        func picker(_ devices: [MicrophoneSelection.Option], recording: String?) -> String {
            MicrophoneSelection.selectedID(preferred: headset.id, available: devices,
                                           systemID: laptop.id, recordingID: recording)
        }
        XCTAssertEqual(picker([headset, laptop], recording: headset.id), headset.id)
        XCTAssertEqual(picker([laptop], recording: headset.id), laptop.id)
        XCTAssertEqual(picker([headset, laptop], recording: laptop.id), laptop.id)
        XCTAssertEqual(picker([headset, laptop], recording: nil), headset.id)
        XCTAssertEqual(MicrophoneSelection.selectedID(
            preferred: "", available: [laptop], systemID: laptop.id
        ), MicrophoneSelection.systemDefaultID)
    }

    func testRecoveryDoesNotSwitchAwayFromAConnectedMic() {
        XCTAssertFalse(AudioCaptureSession.shouldRecover(connected: true, suspended: false))
        XCTAssertTrue(AudioCaptureSession.shouldRecover(connected: false, suspended: false))
        XCTAssertTrue(AudioCaptureSession.shouldRecover(connected: true, suspended: true))
    }
}
