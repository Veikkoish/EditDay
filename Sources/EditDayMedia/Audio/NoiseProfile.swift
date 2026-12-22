import Foundation

/// The steady background of a recording: mean power per FFT bin over its quietest frames, after the rumble filter.
struct NoiseProfile {
    /// Quietest share of the recording that counts as background.
    static let quietShare = 0.2
    /// Frames below this level are digital silence (gaps, encoder padding), not room noise.
    static let silenceDB: Float = -110
    /// Analysed frames, spread evenly over long recordings to bound memory.
    static let maxFrames = 6_000

    let size: Int
    var power: [Float]

    /// The rumble filter: 4th-order Butterworth high-pass response at 150 Hz, per bin (amplitude).
    static func highPass(size: Int, cutoff: Double = 150) -> [Float] {
        (0..<size / 2).map { k in
            let f = SpectralFrame.hertz(bin: Double(k), size: size)
            return f > 0 ? Float(1 / sqrt(1 + pow(cutoff / f, 8))) : 0
        }
    }

    /// Learns the background from the whole file. Blocking.
    static func learn(_ reader: SoundReader, size: Int, flag: CancelFlag) throws(MediaError) -> NoiseProfile {
        let fft = try SpectralFrame(size: size)
        let total = Int(reader.duration * SoundReader.rate), channels = reader.channels
        let step = max(size / 2, total / maxFrames)
        var collector = Collector(fft: fft, channels: channels, step: step)
        try reader.stream(first: 0, frames: total, flag: flag) { part, _ in collector.add(part) }
        return collector.profile()
    }

    /// Learns the background from interleaved samples in memory.
    static func learn(samples: [Float], channels: Int, size: Int) throws(MediaError) -> NoiseProfile {
        let fft = try SpectralFrame(size: size)
        var collector = Collector(fft: fft, channels: channels, step: max(size / 2, samples.count / channels / maxFrames))
        collector.add(samples)
        return collector.profile()
    }

    private struct Collector {
        let fft: SpectralFrame, channels: Int, step: Int
        let filter: [Float]
        var pending: [Float] = []
        var spectra: [[Float]] = []

        init(fft: SpectralFrame, channels: Int, step: Int) {
            self.fft = fft; self.channels = channels; self.step = step
            filter = NoiseProfile.highPass(size: fft.size).map { $0 * $0 }
        }

        mutating func add(_ part: [Float]) {
            pending += part
            var start = 0
            let frames = pending.count / channels
            while start + max(step, fft.size) <= frames {
                var power = [Float](repeating: 0, count: fft.bins)
                for c in 0..<channels {
                    fft.forward(pending, start: start, channel: c, channels: channels)
                    fft.addPower(to: &power, weight: 1 / Float(channels))
                }
                for k in power.indices { power[k] *= filter[k] }
                spectra.append(power)
                start += step
            }
            pending.removeFirst(start * channels)
        }

        func profile() -> NoiseProfile {
            var profile = NoiseProfile(size: fft.size, power: [Float](repeating: 0, count: fft.bins))
            let ranked = spectra.map { ($0.reduce(0, +), $0) }.sorted { $0.0 < $1.0 }
            let quiet = ranked.prefix(max(1, Int((Double(ranked.count) * NoiseProfile.quietShare).rounded(.up))))
            // Mostly digital silence means there is no room noise to remove.
            let floor = powf(10, NoiseProfile.silenceDB / 10)
            let heard = quiet.filter { $0.0 > floor }
            guard !heard.isEmpty, heard.count * 2 >= quiet.count else { return profile }
            for (_, power) in heard {
                for k in power.indices { profile.power[k] += power[k] / Float(heard.count) }
            }
            // One frame's bins scatter widely, so neighbours are averaged.
            let raw = profile.power
            for k in raw.indices {
                let near = max(1, k - 1)...min(raw.count - 1, k + 1)
                profile.power[k] = k == 0 ? 0 : raw[near].reduce(0, +) / Float(near.count)
            }
            return profile
        }
    }
}
