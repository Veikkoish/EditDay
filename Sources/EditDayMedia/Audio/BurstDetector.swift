import Foundation

/// Finds sounds that are not tones (knocks, clicks, speech) as jumps above the background in short FFT frames.
enum BurstDetector {
    static let size = 256
    static let hop = 128
    /// Mean power above the background, averaged over all frequencies: start (6 dB) and end (2 dB).
    private static let startRatio: Float = 4
    private static let endRatio: Float = 1.6
    /// A sound ends after this long near the background.
    private static let quietSeconds = 0.05
    /// A rise this large (10 dB) inside a sound starts a new one.
    private static let jump: Float = 10

    /// Leakage per bin relative to the whole frame (-60 dB).
    private static let leak: Float = 1e-6

    struct Burst { var start: Double, end: Double }

    static func bursts(in samples: [Float], tones: [ToneTracker.Tone], flag: CancelFlag) throws(MediaError) -> [Burst] {
        let noise = try ToneTracker.floored(NoiseProfile.learn(samples: samples, channels: 1, size: size))
        let fft = try SpectralFrame(size: size)
        let filter = NoiseProfile.highPass(size: size).map { $0 * $0 }
        let starts = Array(stride(from: 0, through: samples.count - size, by: hop))
        func seconds(_ frame: Int) -> Double { Double(starts[frame] + size / 2) / SoundReader.rate }
        let binWidth = SpectralFrame.hertz(bin: 1, size: size)

        let levels = starts.indices.map { frame -> Float in
            var p = [Float](repeating: 0, count: fft.bins)
            fft.forward(samples, start: starts[frame])
            fft.addPower(to: &p)
            let now = seconds(frame)
            var used = [Bool](repeating: true, count: fft.bins)
            used[0] = false
            for tone in tones where now >= tone.start - 0.03 && now <= tone.end + 0.05 {
                for hertz in tone.partials {
                    let bin = Int((hertz / binWidth).rounded())
                    for k in max(0, bin - 3)...min(fft.bins - 1, max(0, bin + 3)) { used[k] = false }
                }
            }
            var sum: Float = 0, count: Float = 0
            // A loud tone leaks a little into every bin; that far below it nothing would be heard anyway.
            let masked = p.reduce(0, +) * leak
            for k in 1..<fft.bins where used[k] { sum += p[k] * filter[k] / (noise[k] + masked); count += 1 }
            return count > 0 ? sum / count : 0
        }
        if flag.isCancelled { throw .io(path: "sound", message: "cancelled") }

        let quiet = Int(quietSeconds * SoundReader.rate) / hop, back = Int(0.04 * SoundReader.rate) / hop
        var found: [Burst] = []
        var start: Int?, loud = 0
        for t in levels.indices {
            guard let from = start else {
                if levels[t] > startRatio { start = t; loud = t }
                continue
            }
            if levels[t] > endRatio { loud = t }
            let before = levels[max(from, t - back)...t].min() ?? 0
            if t - from > back, levels[t] > startRatio, levels[t] > before * jump, levels[t] > (levels[from..<t].suffix(3).max() ?? 0) {
                found.append(Burst(start: seconds(from), end: seconds(t)))
                start = t; loud = t
            } else if t - loud >= quiet {
                found.append(Burst(start: seconds(from), end: seconds(loud)))
                start = nil
            }
        }
        if let from = start { found.append(Burst(start: seconds(from), end: seconds(loud))) }
        return found
    }
}
