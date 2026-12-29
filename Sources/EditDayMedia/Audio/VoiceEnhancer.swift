import Accelerate
import Foundation

/// Makes a voice clearer and more even: a speech equaliser, then a gentle compressor whose level is given back, so that the voice is
/// as loud as it was. All of it follows the file's own loudness, so a quiet recording is treated like a loud one.
///
/// It takes two rounds over the sound. `Listener` hears all of it and works out the volume of every millisecond; `Player` then
/// applies the equaliser and that volume. Nothing is moved in time: the filters have no delay to make up for and the compressor
/// looks ahead in what was heard.
enum VoiceEnhancer {
    static let rate = SoundReader.rate
    /// Frames of one step of the volume: 1 ms.
    static let hop = 48

    // At amount 1. At 0.5, the default, half as many decibels and a ratio of 2.5:1.
    static let mudHz = 320.0, mudDB = -4.0, presenceHz = 3_800.0, presenceDB = 4.0, rumbleHz = 80.0
    static func ratio(_ amount: Double) -> Double { 1 + 3 * amount }
    /// Where the compressor begins, relative to the loudness of the voice, and how wide its soft bend is.
    static let thresholdDB = -2.0, kneeDB = 10.0
    static let attack = 0.006, release = 0.18, lookAhead = 6
    /// An s has most of its sound above `hissHz` and is soft, so a compressor brings it forward. Such moments are turned down again, by
    /// `hissDB` at amount 1.
    static let hissHz = 5_500.0, hissDB = 5.0, hissShare = 0.35...0.75
    /// Of the file that is made; an export limits everything together once more.
    static let ceilingDBTP = -0.3

    // MARK: - Equaliser

    static func equaliser(_ amount: Double) -> [KWeighting.Biquad] {
        [highPass(rumbleHz), peak(mudHz, q: 1, gainDB: mudDB * amount), peak(presenceHz, q: 0.9, gainDB: presenceDB * amount)]
    }

    private static func highPass(_ hz: Double) -> KWeighting.Biquad {
        let w = 2 * Double.pi * hz / rate, alpha = sin(w) * 0.5.squareRoot(), c = cos(w), a0 = 1 + alpha
        return .init(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
    }

    private static func peak(_ hz: Double, q: Double, gainDB: Double) -> KWeighting.Biquad {
        let w = 2 * Double.pi * hz / rate, alpha = sin(w) / (2 * q), c = cos(w), a = pow(10, gainDB / 40), a0 = 1 + alpha / a
        return .init(b0: (1 + alpha * a) / a0, b1: -2 * c / a0, b2: (1 - alpha * a) / a0, a1: -2 * c / a0, a2: (1 - alpha / a) / a0)
    }

    // MARK: - Compressor

    /// Decibels taken away from a sound `over` decibels above the threshold.
    static func reduction(over: Double, amount: Double) -> Double {
        let slope = 1 - 1 / ratio(amount)
        if over <= -kneeDB / 2 { return 0 }
        let bend = over + kneeDB / 2
        return over >= kneeDB / 2 ? slope * over : slope * bend * bend / (2 * kneeDB)
    }

    /// Decibels to add when the limiter took more than a twentieth of a decibel of the loudness; nil when it is fine.
    static func shortfall(of after: Double, before: Double) -> Double? {
        let missing = before + 0.1 - after
        return before > DSP.loudnessFloorLUFS + 0.1 && missing > 0.05 ? missing : nil
    }
    /// Rounds of the above, for recordings that were as loud as they can be already.
    static let tries = 6

    /// The volume at the start of every step, make-up included, one more than there are steps.
    static func gains(power: [Double], hiss: [Double], heard: [Double], shaped: [Double], amount: Double) -> [Float] {
        let before = loudness(heard), level = loudness(shaped)
        // Silence, or too short to say how loud it is.
        guard before > DSP.loudnessFloorLUFS + 0.1, level > DSP.loudnessFloorLUFS + 0.1 else { return [Float](repeating: 1, count: power.count + 1) }
        let threshold = level + thresholdDB
        func step(_ seconds: Double) -> Double { 1 - exp(-Double(hop) / rate / seconds) }
        let falling = step(attack), rising = step(release), half = 5
        // Ten steps: from `lookAhead - half` after the moment on, up to `lookAhead + half` after it. A step more would never be taken off again.
        let first = power.indices.clamped(to: lookAhead - half..<lookAhead + half)
        var sum = power[first].reduce(0, +), hissing = hiss[first].reduce(0, +), reduced = 0.0, softened = 0.0
        var volume = [Double](repeating: 1, count: power.count + 1)
        for i in volume.indices {
            // The level of 10 ms around the moment that is `lookAhead` steps away.
            let now: Double = 10 * log10(max(1e-12, sum / Double(2 * half)))
            let wanted = reduction(over: now - threshold, amount: amount)
            reduced += (wanted - reduced) * (wanted > reduced ? falling : rising)
            let share = (hissing / max(1e-12, sum) - hissShare.lowerBound) / (hissShare.upperBound - hissShare.lowerBound)
            softened += (hissDB * amount * min(1, max(0, share)) - softened) * falling
            volume[i] = pow(10, -(reduced + softened) / 20)
            let next = i + lookAhead + half, last = i + lookAhead - half
            if next < power.count { sum += power[next]; hissing += hiss[next] }
            if last >= 0, last < power.count { sum = max(0, sum - power[last]); hissing = max(0, hissing - hiss[last]) }
        }
        let after = loudness(zip(shaped, volume).map { $0 * $1 * $1 })
        // A tenth above, so that rounding never leaves the voice quieter.
        let makeUp = pow(10, min(12, max(-12, before - after + 0.1)) / 20)
        return volume.map { Float($0 * makeUp) }
    }

    /// Integrated loudness from K-weighted energy per step (sum over its frames and channels).
    static func loudness(_ energy: [Double]) -> Double {
        let steps = Int(rate) / 10 / hop, parts = energy.count / steps
        guard parts >= 4 else { return DSP.loudnessFloorLUFS }
        let sums: [Double] = (0..<parts).map { part in vDSP.sum(energy[part * steps..<(part + 1) * steps]) }, frames = Double(4 * steps * hop)
        return LoudnessMeter.gate((0..<parts - 3).map { vDSP.sum(sums[$0..<$0 + 4]) / frames })
    }

    // MARK: - The two rounds

    /// First round. Every block but the last is a whole number of steps.
    final class Listener {
        private let channels: Int, equaliser: FilterChain, high: FilterChain, heard: LoudnessTrack, shaped: LoudnessTrack
        private var power: [Double] = [], hiss: [Double] = []

        init(channels: Int, amount: Double) throws(MediaError) {
            self.channels = channels
            equaliser = try FilterChain(VoiceEnhancer.equaliser(amount), channels: channels)
            high = try FilterChain([highPass(hissHz)], channels: channels)
            heard = try LoudnessTrack(channels: channels)
            shaped = try LoudnessTrack(channels: channels)
        }

        var loudness: Double { heard.loudness }

        func hear(_ block: [Float]) {
            let frames = block.count / channels, steps = (frames + hop - 1) / hop, first = power.count
            power += [Double](repeating: 0, count: steps)
            hiss += [Double](repeating: 0, count: steps)
            for c in 0..<channels {
                let sound = VoiceEnhancer.channel(c, of: block, channels: channels), clear = equaliser.run(sound, channel: c)
                let sharp = high.run(clear, channel: c)
                heard.add(sound, channel: c)
                shaped.add(clear, channel: c)
                for s in 0..<steps {
                    let range = s * hop..<min(frames, (s + 1) * hop)
                    // One volume for all channels: the louder one decides, so the voice stays where it is.
                    let level = vDSP.sumOfSquares(clear[range]) / Double(range.count)
                    if c == 0 || level > power[first + s] { (power[first + s], hiss[first + s]) = (level, vDSP.sumOfSquares(sharp[range]) / Double(range.count)) }
                }
            }
        }

        func gains(_ amount: Double) -> [Float] { VoiceEnhancer.gains(power: power, hiss: hiss, heard: heard.energy, shaped: shaped.energy, amount: amount) }
    }

    /// Second round, over the same blocks.
    final class Player {
        private let channels: Int, equaliser: FilterChain, gains: [Float]
        private var step = 0

        /// `louder`: decibels on top.
        init(channels: Int, amount: Double, gains: [Float], louder: Double = 0) throws(MediaError) {
            self.channels = channels
            self.gains = louder == 0 ? gains : vDSP.multiply(Float(pow(10, louder / 20)), gains)
            equaliser = try FilterChain(VoiceEnhancer.equaliser(amount), channels: channels)
        }

        func play(_ block: [Float]) -> [Float] {
            let frames = block.count / channels, steps = (frames + hop - 1) / hop
            var volume = [Float](repeating: 0, count: steps * hop)
            volume.withUnsafeMutableBufferPointer { all in
                guard let base = all.baseAddress else { return }
                for s in 0..<steps {
                    var from = gains[min(gains.count - 1, step + s)]
                    var by = (gains[min(gains.count - 1, step + s + 1)] - from) / Float(hop)
                    vDSP_vramp(&from, &by, base + s * hop, 1, vDSP_Length(hop))
                }
            }
            step += steps
            var out = [Float](repeating: 0, count: block.count)
            for c in 0..<channels {
                let clear = vDSP.doubleToFloat(equaliser.run(VoiceEnhancer.channel(c, of: block, channels: channels), channel: c))
                out.withUnsafeMutableBufferPointer { all in
                    guard let base = all.baseAddress else { return }
                    vDSP_vmul(clear, 1, volume, 1, base + c, vDSP_Stride(channels), vDSP_Length(frames))
                }
            }
            return out
        }
    }

    fileprivate static func channel(_ c: Int, of block: [Float], channels: Int) -> [Double] {
        let frames = block.count / channels
        return [Double](unsafeUninitializedCapacity: frames) { part, count in
            count = frames
            block.withUnsafeBufferPointer { all in
                guard frames > 0, let from = all.baseAddress, let to = part.baseAddress else { return }
                vDSP_vspdp(from + c, channels, to, 1, vDSP_Length(frames))
            }
        }
    }

    /// Sound that is there in full, for tests and short pieces.
    static func process(_ samples: [Float], channels: Int, amount: Double) throws(MediaError) -> [Float] {
        let block = Int(rate) * channels, parts = stride(from: 0, to: samples.count, by: block).map { Array(samples[$0..<min(samples.count, $0 + block)]) }
        let listener = try Listener(channels: channels, amount: amount)
        for part in parts { listener.hear(part) }
        let gains = listener.gains(amount)
        var out: [Float] = [], louder = 0.0
        for _ in 0..<tries {
            let player = try Player(channels: channels, amount: amount, gains: gains, louder: louder), track = try LoudnessTrack(channels: channels)
            out = parts.flatMap { player.play($0) }
            Limiter.process(&out, sampleRate: rate, channels: channels, ceilingDBTP: ceilingDBTP)
            track.add(out)
            guard let missing = shortfall(of: track.loudness, before: listener.loudness) else { break }
            louder += missing
        }
        return out
    }
}

/// Loudness of a sound that comes in blocks. Every block but the last is a whole number of steps.
final class LoudnessTrack {
    /// K-weighted, per step of `VoiceEnhancer.hop`, over all channels.
    private(set) var energy: [Double] = []
    private let weighting: FilterChain, channels: Int
    private var first = 0

    init(channels: Int) throws(MediaError) {
        self.channels = channels
        weighting = try FilterChain([KWeighting.shelf(sampleRate: SoundReader.rate), KWeighting.highPass(sampleRate: SoundReader.rate)], channels: channels)
    }

    /// Channel 0 comes first in every block.
    func add(_ sound: [Double], channel: Int) {
        let hop = VoiceEnhancer.hop, steps = (sound.count + hop - 1) / hop, weighted = weighting.run(sound, channel: channel)
        if channel == 0 {
            first = energy.count
            energy += [Double](repeating: 0, count: steps)
        }
        for s in 0..<steps { energy[first + s] += vDSP.sumOfSquares(weighted[s * hop..<min(sound.count, (s + 1) * hop)]) }
    }

    func add(_ block: [Float]) { for c in 0..<channels { add(VoiceEnhancer.channel(c, of: block, channels: channels), channel: c) } }

    var loudness: Double { VoiceEnhancer.loudness(energy) }
}

/// Second-order filters one after the other that go on from block to block.
final class FilterChain {
    private let setup: vDSP_biquad_SetupD
    private var memory: [[Double]]

    init(_ filters: [KWeighting.Biquad], channels: Int) throws(MediaError) {
        guard let setup = vDSP_biquad_CreateSetupD(filters.flatMap(\.array), vDSP_Length(filters.count)) else {
            throw .io(path: "", message: "no memory for the sound")
        }
        self.setup = setup
        memory = Array(repeating: [Double](repeating: 0, count: 2 * filters.count + 2), count: channels)
    }

    deinit { vDSP_biquad_DestroySetupD(setup) }

    func run(_ sound: [Double], channel: Int) -> [Double] {
        var out = [Double](repeating: 0, count: sound.count)
        if !sound.isEmpty { vDSP_biquadD(setup, &memory[channel], sound, 1, &out, 1, vDSP_Length(sound.count)) }
        return out
    }
}
