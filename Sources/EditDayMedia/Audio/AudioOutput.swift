import CoreAudio
import Foundation

/// What the Mac plays sound through right now.
public enum AudioOutput {
    /// Whether a microphone in the room can hear it: anything but wired headphones and Bluetooth, which is nearly always
    /// headphones and too late for echo cancelling anyway.
    public static var isHeardInRoom: Bool {
        guard let device: AudioObjectID = value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, 0),
              device != kAudioObjectUnknown else { return false }
        let transport: UInt32 = value(device, kAudioDevicePropertyTransportType, 0) ?? 0
        let source: UInt32? = value(device, kAudioDevicePropertyDataSource, 0, scope: kAudioObjectPropertyScopeOutput)
        let terminals = streams(of: device).compactMap { stream -> UInt32? in value(stream, kAudioStreamPropertyTerminalType, 0) }
        return isHeardInRoom(transport: transport, source: source, terminals: terminals)
    }

    static func isHeardInRoom(transport: UInt32, source: UInt32?, terminals: [UInt32]) -> Bool {
        let headphoneSource: UInt32 = 0x6864_706E  // 'hdpn'
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE { return false }
        return source != headphoneSource && !terminals.contains(kAudioStreamTerminalTypeHeadphones)
    }

    /// The Core Audio device behind an `AVCaptureDevice` id.
    static func device(uid: String) -> AudioObjectID? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name = uid as CFString, device = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ empty: T,
                                                  scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var result = empty, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr ? result : nil
    }

    private static func streams(of device: AudioObjectID) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &ids) == noErr ? ids : []
    }
}
