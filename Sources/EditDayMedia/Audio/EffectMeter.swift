import Foundation

/// The one sound to use from an effect file, in the file's own seconds.
public struct EffectShape: Sendable, Equatable {
    public var start: Double
    /// Its loudest moment.
    public var peak: Double
    public var end: Double
    /// Its loudest 50 ms, in dBFS. Comparable with `EffectMeter.speechLevel`.
    public var levelDB: Double

    public init(start: Double, peak: Double, end: Double, levelDB: Double) {
        self.start = start; self.peak = peak; self.end = end; self.levelDB = levelDB
    }
}

/// Finds where the sound in an effect file begins, is loudest and ends. Such files often have silence in front, long tails, or
/// the same sound several times; the first good one is taken.
public enum EffectMeter {
    /// Longer files are not effects.
    public static let maxSeconds = 120.0
    static let step = 0.002, window = 0.05
    /// Quieter than this against the loudest moment is not part of the sound.
    static let floorDB = -34.0

    /// `run`: a series of sounds (typing) rather than one, so short pauses belong to it. Throws `.noTracks` for silence.
    public static func measure(_ file: URL, run: Bool) async throws(MediaError) -> EffectShape {
        let samples = try await mono(file, from: 0, seconds: maxSeconds)
        guard let shape = shape(samples, run: run) else { throw .noTracks(path: file.path) }
        return shape
    }

    /// How loud somebody speaks around a moment of a recording, in dBFS; nil when nothing is heard there.
    public static func speechLevel(_ file: URL, around time: Double) async -> Double? {
        guard let samples = try? await mono(file, from: max(0, time - 5), seconds: 10) else { return nil }
        // The loud syllables, not the pauses.
        let levels = rms(samples, seconds: window, hop: window).sorted()
        guard !levels.isEmpty else { return nil }
        let level = DSP.amplitudeToDB(Double(levels[min(levels.count - 1, levels.count * 95 / 100)]))
        return level > -55 ? level : nil
    }

    static func shape(_ samples: [Float], run: Bool) -> EffectShape? {
        let fine = rms(samples, seconds: step * 2, hop: step)
        guard let top = fine.max(), top > 0.0005 else { return nil }
        let quiet = top * Float(DSP.dbToAmplitude(floorDB)), good = top * Float(DSP.dbToAmplitude(-8))
        let pause = Int((run ? 1.0 : 0.12) / step)
        var regions: [Range<Int>] = [], first: Int?, last = 0
        for i in fine.indices where fine[i] > quiet {
            if let begun = first, i - last > pause { regions.append(begun..<last + 1); first = i }
            if first == nil { first = i }
            last = i
        }
        if let first { regions.append(first..<last + 1) }
        guard let region = regions.first(where: { fine[$0].contains { $0 >= good } }) else { return nil }
        // The top of a smooth sound, not a stray sample of it.
        let smooth = rms(samples, seconds: 0.02, hop: step)
        let peak = region.max { smooth[$0] < smooth[$1] } ?? region.lowerBound
        let wide = rms(samples, seconds: window, hop: step)
        let level = wide[region].max() ?? top
        return EffectShape(start: Double(region.lowerBound) * step, peak: Double(peak) * step, end: Double(region.upperBound) * step,
                           levelDB: DSP.amplitudeToDB(Double(level)))
    }

    /// RMS of `seconds` around every `hop`.
    private static func rms(_ samples: [Float], seconds: Double, hop: Double) -> [Float] {
        var sums = [Double](repeating: 0, count: samples.count + 1)
        for i in samples.indices { sums[i + 1] = sums[i] + Double(samples[i]) * Double(samples[i]) }
        let half = max(1, Int(seconds * SoundReader.rate / 2)), step = max(1, Int(hop * SoundReader.rate))
        return stride(from: 0, to: samples.count, by: step).map { at in
            let low = max(0, at - half), high = min(samples.count, at + half)
            return Float((max(0, sums[high] - sums[low]) / Double(high - low)).squareRoot())
        }
    }

    private static func mono(_ file: URL, from: Double, seconds: Double) async throws(MediaError) -> [Float] {
        let reader = try await SoundReader.open(file)
        return try await BlockingIO.run { (flag) throws(MediaError) in
            let first = Int(from * SoundReader.rate), length = min(seconds, max(0, reader.duration - from))
            let frames = Int(length * SoundReader.rate), channels = reader.channels
            let samples = try reader.read(first: first, frames: frames, flag: flag)
            guard channels > 1 else { return samples }
            return (0..<frames).map { i in
                var sum: Float = 0
                for c in 0..<channels { sum += samples[i * channels + c] }
                return sum / Float(channels)
            }
        }
    }
}
