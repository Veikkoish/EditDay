import EditDayMedia
import Foundation

/// What the recorder needs from a capture device; `VoiceCapture` is the real one.
public protocol AudioCapturing: Sendable {
    /// `withoutSpeakers`: leave out what the Mac plays while recording, where that is possible.
    func start(deviceID: String?, file: URL, withoutSpeakers: Bool) async throws
    func stop() async throws -> URL
    /// The recording ended without `stop`, for example because the microphone was unplugged.
    var endedByItself: Bool { get }
    /// How loud it was since the last call, 0 to 1.
    func level() -> Double
}

extension AudioCapturing {
    public var endedByItself: Bool { false }
    public func level() -> Double { 0 }
}

/// The microphone. It takes the speakers' sound out when the room can hear them, and records plainly with headphones on
/// or when the Mac cannot do it with the chosen devices.
public final class VoiceCapture: AudioCapturing, @unchecked Sendable {
    private let plain = AudioRecorder(), clean = EchoFreeRecorder()
    private let lock = NSLock()
    private var cleaning = false

    public init() {}

    private var isCleaning: Bool { lock.withLock { cleaning } }

    public func start(deviceID: String?, file: URL, withoutSpeakers: Bool) async throws {
        guard await AudioInputDevices.requestAccess() else { throw AudioRecorderError.accessDenied }
        if withoutSpeakers, AudioOutput.isHeardInRoom {
            do {
                try await clean.start(deviceID: deviceID, file: file)
                lock.withLock { cleaning = true }
                return
            } catch { try Task.checkCancellation() }
        }
        lock.withLock { cleaning = false }
        try await plain.start(deviceID: deviceID, file: file)
    }

    public func stop() async throws -> URL { try await isCleaning ? clean.stop() : plain.stop() }
    public var endedByItself: Bool { isCleaning ? clean.endedByItself : plain.endedByItself }
    public func level() -> Double { isCleaning ? clean.level() : plain.level() }
}
