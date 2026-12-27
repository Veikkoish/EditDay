@preconcurrency import AVFoundation
import Foundation

/// Records one audio input to an m4a file without what the Mac's speakers play, with Apple's voice processing.
/// One recording at a time.
public final class EchoFreeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var file: AVAudioFile?
    private var url: URL?
    private var observer: (any NSObjectProtocol)?
    private var loudest: Float = 0
    private var frames: Int64 = 0
    private var failure: (any Error)?
    private var ended = false

    public init() {}

    public var endedByItself: Bool { lock.withLock { ended } }

    /// The loudest sample since the last call, 0 to 1.
    public func level() -> Double { lock.withLock { defer { loudest = 0 }; return Double(loudest) } }

    /// Returns once sound is flowing. Throws when this Mac cannot do it with these devices; nothing is running then.
    public func start(deviceID: String?, file url: URL) async throws {
        let engine = AVAudioEngine()
        do {
            try prepare(engine, deviceID: deviceID, url: url)
            try engine.start()
            for _ in 0..<150 {
                if let failure = lock.withLock({ failure }) { throw failure }
                if lock.withLock({ frames > 0 }) { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw AudioRecorderError.failed("the microphone sent no sound.")
        } catch {
            tearDown()
            try? FileManager.default.removeItem(at: url)
            throw error as? AudioRecorderError ?? .failed(error.localizedDescription)
        }
    }

    public func stop() async throws -> URL {
        let (url, failure, frames) = lock.withLock { (self.url, self.failure, self.frames) }
        tearDown()
        if let failure { throw AudioRecorderError.failed(failure.localizedDescription) }
        guard let url, frames > 0 else { throw AudioRecorderError.failed("nothing was recorded.") }
        return url
    }

    private func prepare(_ engine: AVAudioEngine, deviceID: String?, url: URL) throws {
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        // The voice stays as loud as it was spoken, and the video stays audible while recording.
        input.isVoiceProcessingAGCEnabled = false
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        if let deviceID {
            guard var device = AudioOutput.device(uid: deviceID), let unit = input.audioUnit else { throw AudioRecorderError.deviceUnavailable }
            // Element 1 is the input side of a voice processing unit.
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 1,
                                              &device, UInt32(MemoryLayout<AudioObjectID>.size))
            guard status == noErr else { throw AudioRecorderError.deviceUnavailable }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false) else {
            throw AudioRecorderError.deviceUnavailable
        }
        // Voice processing runs input and output together, so the output side needs something to play: silence.
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: mono)
        engine.mainMixerNode.outputVolume = 0
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        lock.withLock {
            self.engine = engine; self.file = file; self.url = url
            loudest = 0; frames = 0; failure = nil; ended = false
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in self?.write(buffer, as: mono) }
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            // A device came or went. The engine stops itself only when it can no longer go on as it was.
            guard let self, !engine.isRunning else { return }
            lock.withLock { if self.frames > 0 { self.ended = true } }
        }
        lock.withLock { self.observer = observer }
    }

    /// The processed voice is the first channel; the others are the raw microphones and what was played.
    private func write(_ buffer: AVAudioPCMBuffer, as mono: AVAudioFormat) {
        guard buffer.frameLength > 0, let source = buffer.floatChannelData?[0],
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength), let target = out.floatChannelData?[0] else { return }
        out.frameLength = buffer.frameLength
        let count = Int(buffer.frameLength), stride = buffer.stride
        var peak: Float = 0
        for i in 0..<count {
            target[i] = source[i * stride]
            peak = max(peak, abs(target[i]))
        }
        lock.withLock {
            guard let file, failure == nil else { return }
            do {
                try file.write(from: out)
                frames += Int64(count)
                loudest = max(loudest, min(1, peak))
            } catch {
                failure = error
                ended = true
            }
        }
    }

    private func tearDown() {
        let (engine, observer) = lock.withLock {
            defer { self.engine = nil; self.observer = nil }
            return (self.engine, self.observer)
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        // Letting go of the file writes its end.
        lock.withLock { file = nil; url = nil; ended = false }
    }
}
