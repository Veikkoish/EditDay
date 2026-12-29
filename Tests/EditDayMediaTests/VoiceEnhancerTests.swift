import Foundation
import Testing
@testable import EditDayMedia

/// What the enhancer does to sounds whose right answer is known.
@Suite struct VoiceEnhancerTests {
    static let rate = 48_000

    static func tone(_ hz: Double, seconds: Double, level: Double = 0.1) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { Float(level * sin(2 * .pi * hz * Double($0) / Double(rate))) }
    }

    /// Like speech to a compressor: a buzz with its overtones and some hiss, in syllables of different loudness, with pauses.
    static func speech(seconds: Double, level: Float = 0.12, hiss: Bool = false, seed: UInt64 = 7) -> [Float] {
        var random = seed
        func noise() -> Double { random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Double(random >> 33) / Double(1 << 30) - 1 }
        let loud = [1.0, 0.35, 0.8, 0.2, 1.6, 0.5, 0, 0.9, 0.3, 1.2, 0, 0]
        // The buzz repeats every 480 / 1.3 frames: a table is faster than twenty sines.
        let wave: [Double] = (0..<4_800).map { n in
            var sum = 0.0
            for k in 1...20 { sum += sin(2 * Double.pi * Double(n * 13 * k) / 4_800 + Double(k)) / Double(k) }
            return sum
        }
        return (0..<Int(seconds * Double(rate))).map { i in
            let t = Double(i) / Double(rate), syllable = Int(t / 0.22), part = (t / 0.22).truncatingRemainder(dividingBy: 1)
            let shape = loud[syllable % loud.count] * pow(sin(.pi * part), 0.5)
            let buzz = hiss ? 0 : wave[i % 4_800]
            let sound = shape * (buzz + (hiss ? 1 : 0.25) * noise())
            return level * Float(sound + 0.002 * noise())
        }
    }

    static func rms(_ samples: some Collection<Float>) -> Double { 10 * log10(max(1e-20, samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count)))) }
    static func loudness(_ samples: [Float], channels: Int = 1) -> Double { LoudnessMeter.measure(samples: samples, sampleRate: Double(rate), channels: channels).integratedLUFS }

    /// The equaliser as it is measured with tones: no rumble, a little less boom, a little more clarity, the rest as it was.
    @Test(arguments: [0.5, 1.0]) func theFrequencyResponse(_ amount: Double) throws {
        func gain(_ hz: Double) throws -> Double {
            let sound = Self.tone(hz, seconds: 1), out = try FilterChain(VoiceEnhancer.equaliser(amount), channels: 1).run(sound.map(Double.init), channel: 0)
            return Self.rms(out[24_000...].map(Float.init)) - Self.rms(sound[24_000...])
        }
        let deep = try gain(30), low = try gain(80), mud = try gain(320), clear = try gain(3_800)
        #expect(deep < -15 && abs(low + 3) < 0.6, "\(deep) \(low)")
        #expect(abs(mud + 4 * amount) < 0.15 && abs(clear - 4 * amount) < 0.15, "\(mud) \(clear)")
        for hz in [130.0, 1_100, 15_000] {
            let change = try gain(hz)
            #expect(abs(change) < 1.3 * amount + 0.6, "\(hz) Hz: \(change)")
        }
    }

    /// Two tones 12 dB apart, both well above the bend, are 12/2.5 dB apart afterwards.
    @Test func theCompressionCurve() throws {
        func out(_ over: Double, _ amount: Double) -> Double { over - VoiceEnhancer.reduction(over: over, amount: amount) }
        #expect(abs(out(20, 0.5) - out(10, 0.5) - 4) < 1e-9 && abs(out(20, 1) - out(10, 1) - 2.5) < 1e-9)
        #expect(out(-5, 0.5) == -5 && out(-40, 1) == -40)
        // Soft: it never jumps and never turns back.
        var last = out(-12, 0.5)
        for x in stride(from: -11.9, through: 12, by: 0.1) { let y = out(x, 0.5); #expect(y > last && y - last <= 0.1 + 1e-9); last = y }

        // The same in sound: a long quiet part, which sets the loudness, then short loud tones.
        let quiet = Self.tone(1_000, seconds: 20, level: 0.05), first = Self.tone(1_000, seconds: 0.6, level: 0.2), second = Self.tone(1_000, seconds: 0.6, level: 0.4)
        let sound = try VoiceEnhancer.process(quiet + first + second, channels: 1, amount: 0.5)
        let a = Self.rms(sound[(quiet.count + 14_400)..<(quiet.count + 26_400)]), b = Self.rms(sound[(quiet.count + first.count + 14_400)...].dropLast(2_400))
        #expect(abs(b - a - 6.02 / 2.5) < 0.15, "\(b - a) dB")
    }

    @Test(arguments: [0.1, 0.5, 1.0], [Float(0.004), 0.12, 0.3]) func asLoudAsBefore(_ amount: Double, _ level: Float) throws {
        let voice = Self.speech(seconds: 12, level: level), out = try VoiceEnhancer.process(voice, channels: 1, amount: amount)
        let change = Self.loudness(out) - Self.loudness(voice)
        #expect(change >= 0 && change < 0.25, "\(change) LU")
        #expect(out.count == voice.count)
        let peak = LoudnessMeter.measure(samples: out, sampleRate: 48_000, channels: 1).truePeakDBTP
        #expect(peak <= VoiceEnhancer.ceilingDBTP + 0.01, "\(peak) dBTP")
    }

    /// Loud syllables come closer to soft ones, the more the higher the amount.
    @Test func theVoiceIsMoreEven() throws {
        let voice = Self.speech(seconds: 12)
        func spread(_ sound: [Float]) -> Double {
            func syllable(_ n: Int) -> Double { let at = Int((Double(n) + 0.3) * 0.22 * 48_000); return Self.rms(sound[at..<at + 4_000]) }
            return syllable(16) - syllable(15)
        }
        let plain = spread(voice), half = spread(try VoiceEnhancer.process(voice, channels: 1, amount: 0.5)), full = spread(try VoiceEnhancer.process(voice, channels: 1, amount: 1))
        #expect(plain - half > 2 && half - full > 0.3 && full > 3, "\(plain) → \(half) → \(full) dB")
    }

    /// An s between vowels is turned down, and what follows it is not. It is `hissDB` × amount, whatever the recording begins with.
    @Test func sharpSoundsStayBehind() throws {
        let tones = [300.0, 12_000, 300, 1_300], sound = (0..<16).flatMap { Self.tone(tones[$0 % 4], seconds: 0.25, level: $0 % 2 == 0 ? 0.1 : 0.02) }
        let out = try VoiceEnhancer.process(sound, channels: 1, amount: 0.5)
        func change(_ n: Int) -> Double { let at = n * 12_000 + 5_000; return Self.rms(out[at..<at + 5_000]) - Self.rms(sound[at..<at + 5_000]) }
        // The equaliser changes the two soft tones alike, up to a few tenths.
        #expect(change(11) - change(9) > 2.1 && change(11) - change(9) < 2.9, "\(change(9)) \(change(11))")
        #expect(abs(change(10) - change(8)) < 0.1)
    }

    /// Quiet recordings are treated like loud ones, both channels alike, and a steady sound stays steady.
    @Test func levelChannelsAndSteadiness() throws {
        let voice = Self.speech(seconds: 6), loud = try VoiceEnhancer.process(voice, channels: 1, amount: 0.5)
        let soft = try VoiceEnhancer.process(voice.map { $0 * 0.1 }, channels: 1, amount: 0.5)
        #expect(zip(loud, soft).allSatisfy { abs($0 - $1 * 10) < 1e-3 })

        let stereo = try VoiceEnhancer.process(voice.flatMap { [$0, $0 * 0.5] }, channels: 2, amount: 0.5)
        #expect(stride(from: 0, to: stereo.count, by: 2).allSatisfy { abs(stereo[$0] - 2 * stereo[$0 + 1]) < 1e-4 })

        let steady = try VoiceEnhancer.process(Self.tone(700, seconds: 5), channels: 1, amount: 1)
        let levels = stride(from: 24_000, to: steady.count - 4_800, by: 4_800).map { Self.rms(steady[$0..<$0 + 4_800]) }
        #expect((levels.max() ?? 0) - (levels.min() ?? -99) < 0.05)
    }

    @Test func silenceAndScrapsAreLeftAlone() throws {
        #expect(try VoiceEnhancer.process([], channels: 1, amount: 0.5).isEmpty)
        #expect(try VoiceEnhancer.process([Float](repeating: 0, count: 100_001), channels: 1, amount: 1) == [Float](repeating: 0, count: 100_001))
        let scrap = try VoiceEnhancer.process(Self.tone(700, seconds: 0.2), channels: 1, amount: 0.5)
        #expect(scrap.count == 9_600 && scrap.allSatisfy { abs($0) < 0.12 })
    }
}
