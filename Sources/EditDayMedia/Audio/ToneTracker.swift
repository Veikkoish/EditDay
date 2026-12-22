import Foundation

/// Finds clear tones: narrow spectral peaks that hold their frequency.
enum ToneTracker {
    static let size = 2_048
    static let hop = 512
    /// A peak stands this far above the background noise (power ratio, 12 dB) …
    private static let aboveNoise: Float = 16
    /// … and above the spectrum next to it (10 dB).
    private static let aboveNeighbours: Float = 10

    struct Tone {
        var start: Double
        var end: Double
        var hertz: Double
        /// Frequencies of this tone and its partials.
        var partials: [Double]
    }

    private struct Track {
        var bins: [Int]
        var energy: [Float]
        var first: Int
        var last: Int
    }

    static func tones(in samples: [Float], minimum: Double, flag: CancelFlag) throws(MediaError) -> [Tone] {
        let noise = try floored(NoiseProfile.learn(samples: samples, channels: 1, size: size))
        let fft = try SpectralFrame(size: size)
        let filter = NoiseProfile.highPass(size: size).map { $0 * $0 }
        // Whole frames only: a cut-off one looks like a click.
        let starts = Array(stride(from: 0, through: samples.count - size, by: hop))
        func power(_ frame: Int) -> [Float] {
            var p = [Float](repeating: 0, count: fft.bins)
            fft.forward(samples, start: starts[frame])
            fft.addPower(to: &p)
            for k in p.indices { p[k] *= filter[k] }
            return p
        }
        func seconds(_ frame: Int) -> Double { Double(starts[frame] + size / 2) / SoundReader.rate }

        var live: [Track] = [], done: [Track] = []
        var totals: [Float] = []
        for frame in starts.indices {
            if flag.isCancelled { throw .io(path: "sound", message: "cancelled") }
            let p = power(frame)
            totals.append(zip(p, noise).reduce(Float(0)) { $0 + max(0, $1.0 - $1.1) })
            var peaks = peaks(p, noise: noise)
            for i in live.indices {
                guard let last = live[i].bins.last,
                      let n = peaks.indices.filter({ abs(peaks[$0].bin - last) <= 1 }).max(by: { peaks[$0].energy < peaks[$1].energy })
                else { continue }
                live[i].bins.append(peaks[n].bin); live[i].energy.append(peaks[n].energy); live[i].last = frame
                peaks.remove(at: n)
            }
            done += live.filter { frame - $0.last > 3 }
            live.removeAll { frame - $0.last > 3 }
            live += peaks.map { Track(bins: [$0.bin], energy: [$0.energy], first: frame, last: frame) }
        }
        done += live

        let needed = Int((minimum * SoundReader.rate / Double(hop)).rounded(.up))
        let steady = done.filter { track in
            guard let low = track.bins.min(), let high = track.bins.max() else { return false }
            return track.last - track.first >= needed && high - low <= 2
        }.sorted { $0.first < $1.first }

        // Partials that start together are one sound.
        var groups: [[Track]] = []
        for track in steady {
            if let g = groups.indices.last(where: { i in groups[i].contains { abs($0.first - track.first) <= 6 } }) {
                groups[g].append(track)
            } else { groups.append([track]) }
        }
        return groups.compactMap { (group: [Track]) -> Tone? in
            guard let main = group.max(by: { $0.energy.reduce(0, +) < $1.energy.reduce(0, +) }) else { return nil }
            // In a clear tone most of the sound is in its few narrow peaks; a sung or spoken vowel spreads out.
            let inPeaks = group.reduce(Float(0)) { $0 + $1.energy.reduce(0, +) }
            let all = totals[main.first...main.last].reduce(0, +)
            guard inPeaks > all * 0.5 else { return nil }
            let bin = main.bins.sorted()[main.bins.count / 2]
            // Follow the decay below the detection threshold, into the noise.
            var last = main.last
            var recent: [Float] = []
            for frame in (main.last + 1)..<max(main.last + 1, starts.count) {
                let p = power(frame)
                recent.append(inBand(p, bin) / max(inBand(noise, bin), 1e-20))
                if recent.count > 6 { recent.removeFirst() }
                guard recent.reduce(0, +) / Float(recent.count) > 2.5 else { break }
                last = frame
            }
            let loudest = main.energy.indices.max { main.energy[$0] < main.energy[$1] } ?? 0
            let hertz = refined(power(min(starts.count - 1, main.first + loudest)), bin)
            let partials = group.map { SpectralFrame.hertz(bin: Double($0.bins[$0.bins.count / 2]), size: size) }
            let end = last == starts.count - 1 ? Double(samples.count) / SoundReader.rate : seconds(last)
            return Tone(start: seconds(main.first), end: end, hertz: hertz, partials: partials)
        }
    }

    /// Never less than a trace of noise, so a synthetic silence does not make everything stand out.
    static func floored(_ profile: NoiseProfile) -> [Float] {
        let least = powf(10, NoiseProfile.silenceDB / 10) / Float(profile.power.count)
        return profile.power.map { max($0, least) }
    }

    private static func inBand(_ p: [Float], _ bin: Int) -> Float { p[max(1, bin - 1)...min(p.count - 1, bin + 1)].reduce(0, +) }

    private static func peaks(_ p: [Float], noise: [Float]) -> [(bin: Int, energy: Float)] {
        var found: [(bin: Int, energy: Float)] = []
        for k in 6..<p.count - 12 where p[k] > noise[k] * aboveNoise && p[k] >= p[k - 1] && p[k] > p[k + 1] {
            let near: [Float] = (Array(p[max(1, k - 12)...k - 5]) + Array(p[k + 5...k + 12])).sorted()
            guard p[k] > near[near.count / 2] * aboveNeighbours else { continue }
            found.append((k, p[k - 2...k + 2].reduce(0, +)))
        }
        return Array(found.sorted { $0.energy > $1.energy }.prefix(12))
    }

    private static func refined(_ p: [Float], _ bin: Int) -> Double {
        guard bin > 1, bin < p.count - 1 else { return SpectralFrame.hertz(bin: Double(bin), size: size) }
        let peak = (bin - 1...bin + 1).max { p[$0] < p[$1] } ?? bin
        guard peak > 1, peak < p.count - 1 else { return SpectralFrame.hertz(bin: Double(peak), size: size) }
        let a = log(Double(max(p[peak - 1], 1e-20))), b = log(Double(max(p[peak], 1e-20))), c = log(Double(max(p[peak + 1], 1e-20)))
        let bend = a - 2 * b + c
        let shift = bend < 0 ? min(0.5, max(-0.5, 0.5 * (a - c) / bend)) : 0
        return SpectralFrame.hertz(bin: Double(peak) + shift, size: size)
    }

    /// Level of one frequency around `time`, every millisecond over 6 ms windows.
    static func envelope(_ samples: [Float], hertz: Double, around time: Double) -> SoundFinder.Envelope {
        let rate = SoundReader.rate, hop = Int(SoundFinder.Envelope.step * rate), half = 3 * hop
        let first = max(0, Int((time - 0.05) * rate) / hop), last = max(first, Int((time + 0.1) * rate) / hop)
        let values = (first..<last).map { n -> Float in
            var re = 0.0, im = 0.0
            for i in max(0, n * hop - half)..<max(0, min(samples.count, n * hop + half)) {
                let w = 0.5 + 0.5 * cos(Double.pi * Double(i - n * hop) / Double(half))
                let phase = 2 * Double.pi * hertz * Double(i) / rate
                re += Double(samples[i]) * w * cos(phase); im += Double(samples[i]) * w * sin(phase)
            }
            return Float((re * re + im * im).squareRoot() / Double(half))
        }
        return SoundFinder.Envelope(start: Double(first) * SoundFinder.Envelope.step, values: values)
    }
}
