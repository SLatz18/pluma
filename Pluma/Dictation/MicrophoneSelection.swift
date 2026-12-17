import AVFoundation
import CoreAudio

/// A pin is a preference. A temporary route must never replace the saved UID.
enum MicrophoneSelection {
    struct Option: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
    }

    static let systemDefaultID = ""

    // The default can still point at a disconnected Bluetooth device. Only
    // choose devices from a fresh discovery snapshot, including for retries.
    static func orderedIDs(preferred: String, available: [String], systemID: String?) -> [String] {
        var rest = available
        var result = [String]()
        for id in [preferred, systemID].compactMap({ $0 }) where !id.isEmpty {
            if let i = rest.firstIndex(of: id) { result.append(rest.remove(at: i)) }
        }
        return result + rest
    }

    static func selectedID(
        preferred: String, available: [Option], systemID: String?, recordingID: String? = nil
    ) -> String {
        let ids = available.map(\.id)
        if let recordingID, ids.contains(recordingID), !preferred.isEmpty || recordingID != systemID {
            return recordingID
        }
        if preferred.isEmpty, let systemID, ids.contains(systemID) { return systemDefaultID }
        return orderedIDs(preferred: preferred, available: ids, systemID: systemID).first ?? systemDefaultID
    }

    static func displayName(
        preferred: String, available: [Option], systemID: String?, recordingID: String? = nil
    ) -> String {
        let selected = selectedID(preferred: preferred, available: available, systemID: systemID, recordingID: recordingID)
        let id = selected.isEmpty ? systemID : selected
        return available.first(where: { $0.id == id })?.name ?? "No microphone available"
    }

    static var systemID: String? { AVCaptureDevice.default(for: .audio)?.uniqueID }

    private static func availableDevices() -> [AVCaptureDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
        )
        let usable = discovery.devices.filter { $0.isConnected && !$0.isSuspended && $0.hasMediaType(.audio) }
        // Prefer a local input if macOS has not yet picked a replacement.
        return usable.filter { $0.transportType == kAudioDeviceTransportTypeBuiltIn }
            + usable.filter { $0.transportType != kAudioDeviceTransportTypeBuiltIn }
    }

    static func availableMicrophones() -> [Option] {
        availableDevices().map { Option(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func candidates(from defaults: UserDefaults = .standard) -> [AVCaptureDevice] {
        let devices = availableDevices()
        let ids = orderedIDs(preferred: Preferences.dictationMicUID(from: defaults),
                             available: devices.map(\.uniqueID), systemID: systemID)
        return ids.compactMap { id in devices.first { $0.uniqueID == id } }
    }

    static func captureDevice(from defaults: UserDefaults = .standard) -> AVCaptureDevice? {
        candidates(from: defaults).first
    }

    static func isPinnedMicrophoneAvailable(from defaults: UserDefaults = .standard) -> Bool {
        let uid = Preferences.dictationMicUID(from: defaults)
        return uid.isEmpty || availableDevices().contains { $0.uniqueID == uid }
    }
}
