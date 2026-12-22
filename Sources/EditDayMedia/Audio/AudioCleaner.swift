import Accelerate
import Foundation

/// Removes rumble and steady background noise: a 150 Hz high-pass and a spectral gate in one overlap-add pass.
///
/// Every bin that stands clearly above the noise profile passes untouched; the rest is turned down by up to 24 dB,
/// never to silence. The decision is made on power averaged over neighbouring bins and frames, single-frame specks are
/// dropped and the gain closes slowly, so noise does not turn into chirps and a tone keeps its natural decay.
/// All channels share one gain, so the stereo image stays put.
enum AudioCleaner {
    static let size = 2_048
    static let hop = size / 4
    static let floorDB: Float = -24
    /// Level above the noise (dB) at which the gate starts to open, and at which it is fully open.
    static let opening: ClosedRange<Float> = 4...10
    /// How fast the gate may close.
    static let releaseDBPerSecond: Float = 140

    /// Long recordings are cleaned block by block; each block sees this much of its neighbours.
    private static let block = hop * 1_600
    static let padding = size * 12

    static func clean(_ samples: [Float], channels: Int, noise: NoiseProfile) throws(MediaError) -> [Float] {
        let frames = samples.count / channels
        guard frames > 0 else { return samples }
        let fft = try SpectralFrame(size: size)
        var out = [Float](repeating: 0, count: samples.count)
        var at = 0
        while at < frames {
            let end = min(frames, at + block)
            let from = max(0, at - padding), to = min(frames, end + padding)
            let piece = cleanBlock(Array(samples[from * channels..<to * channels]), channels: channels, noise: noise, fft: fft)
            out.replaceSubrange(at * channels..<end * channels, with: piece[(at - from) * channels..<(end - from) * channels])
            at = end
        }
        return out
    }

    private static func cleanBlock(_ samples: [Float], channels: Int, noise: NoiseProfile, fft: SpectralFrame) -> [Float] {
        let frames = samples.count / channels
        // Frames reach past both ends, so every sample is covered by four windows.
        let starts = Array(stride(from: -size + hop, to: frames, by: hop))
        let filter = NoiseProfile.highPass(size: size), energy = filter.map { $0 * $0 }
        var power = starts.map { start -> [Float] in
            var p = [Float](repeating: 0, count: fft.bins)
            for c in 0..<channels {
                fft.forward(samples, start: start, channel: c, channels: channels)
                fft.addPower(to: &p, weight: 1 / Float(channels))
            }
            vDSP.multiply(p, energy, result: &p)
            return p
        }
        let gains = gate(&power, noise: noise.power)
        var out = [Float](repeating: 0, count: samples.count)
        for (start, gain) in zip(starts, gains) {
            let shaped = vDSP.multiply(gain, filter)
            for c in 0..<channels {
                fft.forward(samples, start: start, channel: c, channels: channels)
                // Squared Hann windows at 75 % overlap add up to 1.5.
                fft.addInverse(gain: shaped, scale: 1 / 1.5, to: &out, start: start, channel: c, channels: channels)
            }
        }
        return out
    }

    /// Amplitude gain per frame and bin.
    private static func gate(_ power: inout [[Float]], noise: [Float]) -> [[Float]] {
        let bins = noise.count, count = power.count
        // How far each bin is open, 0…1.
        var open = [[Float]](repeating: [Float](repeating: 0, count: bins), count: count)
        for t in 0..<count {
            let near = max(0, t - 1)...min(count - 1, t + 1)
            var sum = [Float](repeating: 0, count: bins)
            for n in near { vDSP.add(sum, power[n], result: &sum) }
            for k in 1..<bins {
                let mean = (sum[max(1, k - 1)] + sum[k] + sum[min(bins - 1, k + 1)]) / Float(3 * near.count)
                guard noise[k] > 0 else { open[t][k] = 1; continue }
                let above = 10 * log10f(max(mean, 1e-20) / noise[k])
                let x = min(1, max(0, (above - opening.lowerBound) / (opening.upperBound - opening.lowerBound)))
                open[t][k] = x * x * (3 - 2 * x)
            }
        }
        let release = releaseDBPerSecond * Float(hop) / Float(SoundReader.rate)
        var held = [Float](repeating: floorDB, count: bins)
        var gains: [[Float]] = []
        gains.reserveCapacity(count)
        for t in 0..<count {
            let a = open[max(0, t - 1)], b = open[t], c = open[min(count - 1, t + 1)]
            for k in 1..<bins {
                let middle = max(min(a[k], b[k]), min(max(a[k], b[k]), c[k]))
                held[k] = max(floorDB * (1 - middle), held[k] - release)
            }
            var gain = [Float](repeating: 0, count: bins)
            for k in 1..<bins {
                let smooth = 0.25 * held[max(1, k - 1)] + 0.5 * held[k] + 0.25 * held[min(bins - 1, k + 1)]
                gain[k] = powf(10, smooth / 20)
            }
            gains.append(gain)
        }
        return gains
    }
}
