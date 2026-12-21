@preconcurrency import AVFoundation
import Foundation

/// One audio input the user can record from.
public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public enum AudioInputDevices {
    /// Microphones and external audio inputs currently connected, default device first.
    public static func available() -> [AudioInputDevice] {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        let devices = found.map { AudioInputDevice(id: $0.uniqueID, name: $0.localizedName) }
        return devices.sorted { ($0.id == defaultID ? 0 : 1, $0.name) < ($1.id == defaultID ? 0 : 1, $1.name) }
    }

    /// Asks for microphone access; true when granted.
    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}
