@preconcurrency import AVFoundation
import Foundation

public enum AudioRecorderError: Error, Equatable, Sendable {
    case deviceUnavailable, accessDenied, failed(String)
    public var message: String {
        switch self {
        case .deviceUnavailable: "The selected audio input is not available."
        case .accessDenied: "Microphone access is off. Allow EditDay in System Settings > Privacy & Security > Microphone."
        case .failed(let text): "Recording failed: " + text
        }
    }
}

/// Records one audio input to an m4a file. One recording at a time.
public final class AudioRecorder: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioFileOutput()
    private let lock = NSLock()
    private var started: CheckedContinuation<Void, Error>?
    private var finished: CheckedContinuation<URL, Error>?
    /// How the recording ended when nobody had asked it to: a microphone that was unplugged, a full disk.
    private var ended: Result<URL, Error>?

    public override init() { super.init() }

    public var endedByItself: Bool { lock.withLock { ended != nil } }

    /// How loud the input is now, 0 to 1.
    public func level() -> Double {
        let decibels = output.connections.flatMap(\.audioChannels).map(\.peakHoldLevel).max() ?? -.infinity
        return decibels.isFinite ? min(1, pow(10, Double(decibels) / 20)) : 0
    }

    /// Starts capturing from `deviceID` (nil: the system default) into `file`. Returns once audio is flowing.
    public func start(deviceID: String?, file: URL) async throws {
        guard await AudioInputDevices.requestAccess() else { throw AudioRecorderError.accessDenied }
        let device = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .audio)
        guard let device else { throw AudioRecorderError.deviceUnavailable }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            session.inputs.forEach { session.removeInput($0) }
            guard session.canAddInput(input) else { session.commitConfiguration(); throw AudioRecorderError.deviceUnavailable }
            session.addInput(input)
            if !session.outputs.contains(output) {
                guard session.canAddOutput(output) else { session.commitConfiguration(); throw AudioRecorderError.deviceUnavailable }
                session.addOutput(output)
            }
            session.commitConfiguration()
        } catch let error as AudioRecorderError { throw error } catch { throw AudioRecorderError.failed(error.localizedDescription) }
        try? FileManager.default.removeItem(at: file)
        session.startRunning()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.withLock { started = continuation; ended = nil }
            output.startRecording(to: file, outputFileType: .m4a, recordingDelegate: self)
        }
    }

    /// Stops and returns the finished file; at once when the recording already ended by itself.
    public func stop() async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let ended: Result<URL, Error>? = lock.withLock {
                if self.ended == nil { finished = continuation }
                defer { self.ended = nil }
                return self.ended
            }
            if let ended { continuation.resume(with: ended) } else { output.stopRecording() }
        }
    }

    public func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        lock.lock(); let continuation = started; started = nil; lock.unlock()
        continuation?.resume()
    }

    public func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                           from connections: [AVCaptureConnection], error: Error?) {
        session.stopRunning()
        // AVFoundation reports a "successful" stop as an error carrying this flag.
        let failure = error.flatMap { ($0 as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true ? nil : $0 }
        let result: Result<URL, Error> = failure.map { .failure(AudioRecorderError.failed($0.localizedDescription)) } ?? .success(outputFileURL)
        let (start, end) = lock.withLock {
            defer { started = nil; finished = nil }
            if started == nil, finished == nil { ended = result }
            return (started, finished)
        }
        start?.resume(throwing: failure.map { AudioRecorderError.failed($0.localizedDescription) } ?? .failed("the input stopped at once."))
        end?.resume(with: result)
    }
}
