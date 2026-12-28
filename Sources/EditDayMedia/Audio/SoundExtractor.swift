import AVFoundation
import EditDayCore
import Foundation

/// One stretch of a recording and where it goes in the extracted file.
public struct SoundPart: Sendable, Equatable {
    public var file: URL
    /// First second to take, in the file's own time.
    public var start: Double
    public var duration: Double
    /// Where the part starts in the new file.
    public var at: Double
    public var gain: Float = 1
    /// Part of the recording that is heard at all; the rest is silent. Nil = everything.
    public var usable: ClosedRange<Double>?
    /// Fades over `usable`, baked into the result.
    public var fades: ClipFades?
    /// Volume points in the recording's own time, baked in too.
    public var volume: [VolumeKeyframe]?

    public init(file: URL, start: Double, duration: Double, at: Double = 0, gain: Float = 1,
                usable: ClosedRange<Double>? = nil, fades: ClipFades? = nil) {
        self.file = file; self.start = start; self.duration = duration; self.at = at
        self.gain = gain; self.usable = usable; self.fades = fades
    }
}

/// Writes parts of recordings, optionally cleaned and levelled, into one 48 kHz float WAV.
public enum SoundExtractor {
    /// Peak after `normalize`, in dBFS.
    public static let peakDB = -6.0
    /// Most that `normalize` raises a quiet sound; more would mostly raise its noise.
    public static let maxGainDB = 40.0
    static let rampSeconds = 0.01

    public struct Options: Sendable, Equatable {
        public var clean: Bool
        public var normalize: Bool
        /// Part of the new file whose peak `normalize` looks at. Nil = all of it.
        public var peakRange: ClosedRange<Double>?
        public init(clean: Bool = false, normalize: Bool = false, peakRange: ClosedRange<Double>? = nil) {
            self.clean = clean; self.normalize = normalize; self.peakRange = peakRange
        }
    }

    /// End of a file's sound in its own seconds. Throws `.noTracks` when it has none.
    public static func duration(of file: URL) async throws(MediaError) -> Double {
        try await SoundReader.open(file).duration
    }

    /// End of a video's picture in its own seconds, where a looping overlay starts over. Nil without a picture.
    public static func pictureEnd(of file: URL) async -> Double? {
        let asset = AVURLAsset(url: file)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let end = try? await track.load(.timeRange).end.seconds, end.isFinite else { return nil }
        return end
    }

    /// Overlapping parts are mixed. Both ends of the file get a 10 ms ramp.
    public static func extract(_ parts: [SoundPart], duration: Double, options: Options = .init(),
                               to destination: URL) async throws(MediaError) {
        var readers: [URL: SoundReader] = [:]
        for part in parts where readers[part.file] == nil { readers[part.file] = try await SoundReader.open(part.file) }
        let opened = readers
        try await BlockingIO.run { (flag) throws(MediaError) in
            let channels = opened.values.map(\.channels).max() ?? 1
            let mix = try render(parts, frames: frame(duration), channels: channels, readers: opened, options: options, flag: flag)
            try write(mix, channels: channels, to: destination)
        }
    }

    // MARK: - Internals

    private static func frame(_ seconds: Double) -> Int { Int((seconds * SoundReader.rate).rounded()) }

    private static func render(_ parts: [SoundPart], frames: Int, channels: Int, readers: [URL: SoundReader],
                               options: Options, flag: CancelFlag) throws(MediaError) -> [Float] {
        var mix = [Float](repeating: 0, count: max(1, frames) * channels)
        var profiles: [URL: NoiseProfile] = [:]
        for part in parts {
            guard let reader = readers[part.file] else { continue }
            let count = frame(part.duration), first = frame(part.start), own = reader.channels
            // Read a little more than asked: the decoder and the noise gate both need a run-up.
            let pad = AudioCleaner.padding
            var samples = try reader.read(first: first - pad, frames: count + 2 * pad, flag: flag)
            if options.clean {
                let noise: NoiseProfile
                if let known = profiles[part.file] { noise = known } else {
                    noise = try NoiseProfile.learn(reader, size: AudioCleaner.size, flag: flag)
                    profiles[part.file] = noise
                }
                samples = try AudioCleaner.clean(samples, channels: own, noise: noise)
            }
            let at = frame(part.at), usable = part.usable
            let from = usable.map { frame($0.lowerBound) - first } ?? 0, to = usable.map { frame($0.upperBound) - first } ?? count
            let low = max(0, from, -at), high = min(count, to, mix.count / channels - at)
            guard high > low else { continue }
            let volume = VolumeCurve(part.volume)
            for i in low..<high {
                var gain = part.gain
                if !volume.keys.isEmpty { gain *= Float(volume.amplitude(at: Double(first + i) / SoundReader.rate)) }
                if let fades = part.fades, let usable {
                    gain *= Float(fades.gain(at: Double(first + i) / SoundReader.rate - usable.lowerBound,
                                             duration: usable.upperBound - usable.lowerBound))
                }
                for c in 0..<channels { mix[(at + i) * channels + c] += samples[(pad + i) * own + min(c, own - 1)] * gain }
            }
        }
        if options.normalize { normalize(&mix, channels: channels, over: options.peakRange) }
        ramp(&mix, channels: channels)
        return mix
    }

    static func normalize(_ samples: inout [Float], channels: Int, over range: ClosedRange<Double>?) {
        let frames = samples.count / channels
        let low = range.map { min(frames, max(0, frame($0.lowerBound))) } ?? 0
        let high = range.map { min(frames, max(low, frame($0.upperBound))) } ?? frames
        let peak = samples[low * channels..<high * channels].reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0 else { return }
        let gain = Float(DSP.dbToAmplitude(min(maxGainDB, peakDB - DSP.amplitudeToDB(Double(peak)))))
        for i in samples.indices { samples[i] *= gain }
    }

    static func ramp(_ samples: inout [Float], channels: Int) {
        let frames = samples.count / channels, length = min(frame(rampSeconds), frames / 2)
        for i in 0..<length {
            let gain = Float(i) / Float(length)
            for c in 0..<channels {
                samples[i * channels + c] *= gain
                samples[(frames - 1 - i) * channels + c] *= gain
            }
        }
    }

    /// Writes to a hidden neighbour first, so a failed run leaves no half-made file.
    private static func write(_ samples: [Float], channels: Int, to destination: URL) throws(MediaError) {
        let fm = FileManager.default, folder = destination.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".\(UUID().uuidString).wav")
        defer { try? fm.removeItem(at: temp) }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeWAV(samples, channels: channels, to: temp)
            try fm.moveItem(at: temp, to: destination)
        } catch let error as MediaError { throw error } catch {
            throw .io(path: destination.path, message: error.localizedDescription)
        }
    }

    private static func writeWAV(_ samples: [Float], channels: Int, to url: URL) throws {
        let chunk = 48_000, frames = samples.count / channels
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SoundReader.rate,
                                         channels: AVAudioChannelCount(channels), interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)),
              let out = buffer.floatChannelData?[0] else { throw MediaError.io(path: url.path, message: "no audio buffer") }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        var at = 0
        while at < frames {
            let count = min(chunk, frames - at)
            for i in 0..<count * channels { out[i] = samples[at * channels + i] }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
            at += count
        }
    }
}
