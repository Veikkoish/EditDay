import Accelerate
import Foundation

/// A distinct sound in a recording, in the file's own seconds.
public struct FoundSound: Sendable, Equatable {
    public var start: Double
    public var end: Double
    /// Sample peak in dBFS, without rumble.
    public var peakDB: Double
    /// Strongest frequency of a clear tone; nil for knocks, clicks and speech.
    public var toneHz: Double?
}

/// Finds the distinct sounds in a recording by comparing it with its own background noise.
///
/// Two detectors run side by side. Tones: narrow peaks that hold their frequency for at least 0.2 s in long FFT
/// frames; they end when their own frequency sinks into the noise, whatever else happens meanwhile. Everything else:
/// jumps in short FFT frames, ignoring the frequencies of tones sounding at that moment. The burst that starts a tone
/// belongs to the tone. Starts are then placed on the waveform's envelope, which is finer than any FFT frame.
public enum SoundFinder {
    static let toneSeconds = 0.2

    public static func find(in file: URL) async throws(MediaError) -> [FoundSound] {
        let reader = try await SoundReader.open(file)
        return try await BlockingIO.run { (flag) throws(MediaError) in
            let frames = Int(reader.duration * SoundReader.rate), channels = reader.channels
            var mono = [Float](repeating: 0, count: frames)
            try reader.stream(first: 0, frames: frames, flag: flag) { part, at in
                for i in 0..<part.count / channels where at + i >= 0 && at + i < frames {
                    for c in 0..<channels { mono[at + i] += part[i * channels + c] / Float(channels) }
                }
            }
            return try find(samples: mono, flag: flag)
        }
    }

    static func find(samples raw: [Float], flag: CancelFlag = CancelFlag()) throws(MediaError) -> [FoundSound] {
        let samples = highPassed(raw)
        let tones = try ToneTracker.tones(in: raw, minimum: toneSeconds, flag: flag)
        let bursts = try BurstDetector.bursts(in: raw, tones: tones, flag: flag)
        var sounds: [FoundSound] = []
        for tone in tones {
            let start = onset(ToneTracker.envelope(samples, hertz: tone.hertz, around: tone.start), near: tone.start)
            sounds.append(FoundSound(start: start, end: max(tone.end, start), peakDB: 0, toneHz: tone.hertz))
        }
        for burst in bursts {
            let start = onset(envelope(samples, around: burst.start), near: burst.start)
            if let tone = sounds.firstIndex(where: { $0.toneHz != nil && abs($0.start - start) < 0.03 }) {
                sounds[tone].start = min(sounds[tone].start, start)
                continue
            }
            // A tone that stops dead makes a click of its own.
            if tones.contains(where: { (-0.04...0.025).contains(start - $0.end) }) { continue }
            // The same jump seen twice.
            if let last = sounds.last, last.toneHz == nil, start - last.start < 0.01 {
                sounds[sounds.count - 1].end = max(last.end, burst.end)
                continue
            }
            sounds.append(FoundSound(start: start, end: max(burst.end, start + 0.005), peakDB: 0, toneHz: nil))
        }
        sounds.sort { $0.start < $1.start }
        for i in sounds.indices {
            // A sound cut off by the next one is measured up to it.
            let next = i + 1 < sounds.count ? sounds[i + 1].start : .infinity
            let from = min(samples.count, Int(sounds[i].start * SoundReader.rate))
            let to = min(samples.count, max(from, Int(min(sounds[i].end, next) * SoundReader.rate)))
            sounds[i].peakDB = DSP.amplitudeToDB(Double(samples[from..<to].reduce(Float(0)) { max($0, abs($1)) }))
        }
        return sounds
    }

    // MARK: - Starts

    /// Amplitude every `step` seconds from `start`.
    struct Envelope {
        static let step = 0.001
        var start: Double
        var values: [Float]
    }

    /// RMS over 2 ms around the expected start.
    private static func envelope(_ samples: [Float], around time: Double) -> Envelope {
        let hop = Int(Envelope.step * SoundReader.rate), first = max(0, Int((time - 0.06) * SoundReader.rate) / hop)
        let last = max(first, Int((time + 0.1) * SoundReader.rate) / hop)
        let values = (first..<last).compactMap { n -> Float? in
            let from = max(0, n * hop - hop), to = min(samples.count, n * hop + hop)
            guard to > from else { return nil }
            return sqrt(samples[from..<to].reduce(Float(0)) { $0 + $1 * $1 } / Float(to - from))
        }
        return Envelope(start: Double(first) * Envelope.step, values: values)
    }

    /// Where the envelope first climbs a fifth of the way from what came before to its peak.
    private static func onset(_ envelope: Envelope, near time: Double) -> Double {
        let values = envelope.values
        guard let top = values.indices.max(by: { values[$0] < values[$1] }), top > 0 else { return max(0, time) }
        let before = values[0...top].min() ?? 0
        let level = before + (values[top] - before) * 0.2
        var i = top
        while i > 0, values[i - 1] > level { i -= 1 }
        return max(0, envelope.start + Double(i) * Envelope.step)
    }

    /// Two Butterworth sections, 150 Hz.
    private static func highPassed(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return samples }
        let w = 2 * Double.pi * 150 / SoundReader.rate
        var coefficients: [Double] = []
        for q in [0.54119610, 1.3065630] {
            let alpha = sin(w) / (2 * q), a0 = 1 + alpha
            coefficients += [(1 + cos(w)) / 2 / a0, -(1 + cos(w)) / a0, (1 + cos(w)) / 2 / a0, -2 * cos(w) / a0, (1 - alpha) / a0]
        }
        guard let setup = vDSP_biquad_CreateSetup(coefficients, 2) else { return samples }
        defer { vDSP_biquad_DestroySetup(setup) }
        var delay = [Float](repeating: 0, count: 6), out = [Float](repeating: 0, count: samples.count)
        vDSP_biquad(setup, &delay, samples, 1, &out, 1, vDSP_Length(samples.count))
        return out
    }
}
