import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Synthetic recordings: no fixture files, fixed random numbers.
struct SyntheticSound {
    static let rate = 48_000.0
    var samples: [Float]
    private var state: UInt64 = 0x9E37_79B9_7F4A_7C15

    init(seconds: Double) { samples = [Float](repeating: 0, count: Int(seconds * Self.rate)) }

    private mutating func random() -> Float {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Float(Double(state % 2_000_001) / 1_000_000 - 1)
    }

    /// White noise at about `db` dBFS RMS.
    mutating func noise(_ db: Double) {
        let scale = Float(pow(10, db / 20) * 3.0.squareRoot())
        for i in samples.indices { samples[i] += random() * scale }
    }

    mutating func tone(_ hertz: Double, db: Double, from: Double = 0, to: Double? = nil, decay: Double = 0) {
        let first = Int(from * Self.rate), last = min(samples.count, to.map { Int($0 * Self.rate) } ?? samples.count)
        for i in first..<last {
            let t = Double(i - first) / Self.rate
            let envelope = decay > 0 ? exp(-t / decay) : 1
            samples[i] += Float(pow(10, db / 20) * envelope * sin(2 * .pi * hertz * t))
        }
    }

    /// A burst of noise dying away in a few milliseconds.
    mutating func knock(at: Double, db: Double, decay: Double = 0.004) {
        let first = Int(at * Self.rate)
        for i in first..<min(samples.count, first + Int(decay * 8 * Self.rate)) {
            samples[i] += random() * Float(pow(10, db / 20) * exp(-Double(i - first) / Self.rate / decay))
        }
    }

    func write(to url: URL, channels: Int = 1) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate,
                                                channels: AVAudioChannelCount(channels), interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        for c in 0..<channels { for i in samples.indices { buffer.floatChannelData![c][i] = samples[i] } }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    static func read(_ url: URL) throws -> (samples: [Float], channels: Int, rate: Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return (Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))),
                Int(file.fileFormat.channelCount), file.fileFormat.sampleRate)
    }

    /// Level in dB of the frequencies `band` between two moments.
    static func level(_ samples: [Float], _ band: ClosedRange<Double>, from: Double, to: Double) throws -> Double {
        let part = Array(samples[Int(from * rate)..<min(samples.count, Int(to * rate))])
        let fft = try SpectralFrame(size: 4_096)
        var power = [Float](repeating: 0, count: fft.bins), count: Float = 0
        for start in stride(from: 0, through: max(0, part.count - fft.size), by: fft.size / 2) {
            fft.forward(part, start: start); fft.addPower(to: &power); count += 1
        }
        let sum = power.indices.filter { band.contains(SpectralFrame.hertz(bin: Double($0), size: fft.size)) }.reduce(Float(0)) { $0 + power[$1] }
        return 10 * log10(Double(max(sum / count, 1e-20)))
    }
}

@Suite(.heavyMedia) struct SoundExtractorTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sound-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func peak(_ s: [Float]) -> Double { 20 * log10(Double(s.map(abs).max() ?? 0)) }

    @Test func takesExactlyThePartWithShortRamps() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var sound = SyntheticSound(seconds: 3)
        sound.tone(440, db: -12)
        try sound.write(to: dir.appendingPathComponent("in.wav"), channels: 2)
        let out = dir.appendingPathComponent("sub/out.wav")
        try await SoundExtractor.extract([SoundPart(file: dir.appendingPathComponent("in.wav"), start: 1.25, duration: 0.5)],
                                         duration: 0.5, to: out)
        let result = try SyntheticSound.read(out)
        #expect(result.channels == 2 && result.rate == 48_000 && result.samples.count == 24_000)
        #expect(result.samples[0] == 0 && result.samples[23_999] == 0)
        for i in stride(from: 480, to: 23_520, by: 97) { #expect(abs(result.samples[i] - sound.samples[60_000 + i]) < 1e-5) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.deletingLastPathComponent().path) == ["out.wav"])
    }

    @Test func partsAreMixedAndSilentOutsideTheUsableStretch() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("in.wav"), out = dir.appendingPathComponent("out.wav")
        var sound = SyntheticSound(seconds: 2)
        sound.tone(440, db: -20)
        try sound.write(to: file)
        try await SoundExtractor.extract([
            SoundPart(file: file, start: 0, duration: 1, usable: 0...0.4),
            SoundPart(file: file, start: 0, duration: 1, gain: 0.5),
        ], duration: 1, to: out)
        let s = try SyntheticSound.read(out).samples
        #expect(abs(peak(Array(s[4_800..<14_400])) - (-20 + 3.52)) < 0.1)
        #expect(abs(peak(Array(s[24_000..<43_200])) - (-20 - 6.02)) < 0.1)
    }

    /// Volume points are in the recording's own time, whichever second the part starts at.
    @Test func volumePointsAreBakedIn() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("in.wav"), out = dir.appendingPathComponent("out.wav")
        var sound = SyntheticSound(seconds: 3)
        sound.tone(440, db: -20)
        try sound.write(to: file)
        var part = SoundPart(file: file, start: 1, duration: 2, at: 0.5)
        part.volume = [VolumeKeyframe(time: 1.5, gainDB: -12), VolumeKeyframe(time: 2, gainDB: 0)]
        try await SoundExtractor.extract([part], duration: 2.5, to: out)
        let s = try SyntheticSound.read(out).samples
        // Recording second 1.5 is at 1.0 of the new file, second 2 at 1.5.
        #expect(abs(peak(Array(s[28_800..<46_000])) + 32) < 0.1)
        #expect(abs(peak(Array(s[74_400..<110_000])) + 20) < 0.1)
    }

    @Test func normalizeRaisesToMinusSixButNeverMoreThanForty() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (level, expected) in [(-30.0, -6.0), (-60.0, -20.0), (-1.0, -6.0)] {
            let file = dir.appendingPathComponent("in\(level).wav"), out = dir.appendingPathComponent("out\(level).wav")
            var sound = SyntheticSound(seconds: 1)
            sound.tone(1_000, db: level)
            try sound.write(to: file)
            try await SoundExtractor.extract([SoundPart(file: file, start: 0, duration: 1)], duration: 1,
                                             options: .init(normalize: true), to: out)
            #expect(abs(peak(try SyntheticSound.read(out).samples) - expected) < 0.05)
        }
    }

    @Test func fileWithoutSoundIsRefused() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("text.wav")
        try Data("no sound here".utf8).write(to: file)
        await #expect(throws: MediaError.self) { try await SoundExtractor.duration(of: file) }
    }

    // MARK: - Cleaning

    @Test func cleaningWithoutNoiseChangesNothingAboveTheRumble() throws {
        var sound = SyntheticSound(seconds: 1)
        sound.tone(1_300, db: -20)
        let silent = NoiseProfile(size: AudioCleaner.size, power: [Float](repeating: 0, count: AudioCleaner.size / 2))
        let clean = try AudioCleaner.clean(sound.samples, channels: 1, noise: silent)
        for i in stride(from: 0, to: clean.count, by: 131) where i > 2_048 && i < clean.count - 2_048 {
            #expect(abs(clean[i] - sound.samples[i]) < 2e-4)
        }
    }

    /// The case the feature was made for: a quiet chime in a rumbling, hissing room.
    @Test func quietChimeSurvivesWhileRumbleAndHissGo() throws {
        var chime = SyntheticSound(seconds: 5)
        chime.tone(1_300, db: -40, from: 2.5, decay: 0.25)
        var noisy = chime
        noisy.tone(45, db: -35)
        noisy.noise(-62)
        let noise = try NoiseProfile.learn(samples: noisy.samples, channels: 1, size: AudioCleaner.size)
        let clean = try AudioCleaner.clean(noisy.samples, channels: 1, noise: noise)
        func change(_ band: ClosedRange<Double>, _ from: Double, _ to: Double) throws -> Double {
            try SyntheticSound.level(clean, band, from: from, to: to) - SyntheticSound.level(noisy.samples, band, from: from, to: to)
        }
        #expect(try change(20...100, 2.5, 4) < -30)
        #expect(try change(2_000...8_000, 2.6, 4) < -18)
        // The tone keeps its level and its decay while it is above the noise.
        for t in stride(from: 2.55, through: 3.2, by: 0.1) {
            let kept = try SyntheticSound.level(clean, 1_200...1_400, from: t, to: t + 0.0854)
            let was = try SyntheticSound.level(chime.samples, 1_200...1_400, from: t, to: t + 0.0854)
            #expect(abs(kept - was) < 1, "at \(t)")
        }
        // No chirps: what is left of the hiss is as even as it was.
        let rest = Array(clean[4_800..<96_000])
        let levels = try stride(from: 0.1, to: 1.7, by: 0.1).map { try SyntheticSound.level(rest, 500...10_000, from: $0, to: $0 + 0.0854) }
        #expect((levels.max() ?? 0) - (levels.min() ?? 0) < 4)
    }

    @Test func longRecordingsHaveNoSeams() throws {
        var sound = SyntheticSound(seconds: 20)
        sound.tone(700, db: -20)
        let silent = NoiseProfile(size: AudioCleaner.size, power: [Float](repeating: 0, count: AudioCleaner.size / 2))
        let clean = try AudioCleaner.clean(sound.samples, channels: 1, noise: silent)
        #expect(clean.count == sound.samples.count)
        let worst = (4_096..<clean.count - 4_096).map { abs(clean[$0] - sound.samples[$0]) }.max() ?? 1
        #expect(worst < 1e-3)
    }

    // MARK: - Finding sounds

    @Test func chimeIsATonalSoundSeparateFromKnocksAroundIt() throws {
        var sound = SyntheticSound(seconds: 5)
        sound.noise(-70)
        sound.tone(50, db: -45)
        sound.knock(at: 1.0, db: -30)
        sound.knock(at: 2.4, db: -35)
        sound.tone(1_300, db: -45, from: 2.5, decay: 0.2)
        sound.tone(3_500, db: -55, from: 2.5, decay: 0.03)
        sound.knock(at: 3.0, db: -45, decay: 0.002)
        let sounds = try SoundFinder.find(samples: sound.samples)
        let starts = sounds.map(\.start)
        #expect(sounds.count == 4, "\(sounds)")
        for (found, real) in zip(starts, [1.0, 2.4, 2.5, 3.0]) { #expect(abs(found - real) < 0.008) }
        let tonal = sounds.filter { $0.toneHz != nil }
        let chime = try #require(tonal.first)
        #expect(tonal.count == 1 && abs((chime.toneHz ?? 0) - 1_300) < 8 && abs(chime.start - 2.5) < 0.008)
        #expect(abs(chime.peakDB - (-43)) < 3)
        // It goes on under the knock at 3.0 and ends in the noise.
        #expect(chime.end > 3.05 && chime.end < 4.2)
    }

    @Test func steadyHumAndNoiseAreNotSounds() throws {
        var sound = SyntheticSound(seconds: 4)
        sound.noise(-60)
        sound.tone(400, db: -50)
        #expect(try SoundFinder.find(samples: sound.samples).isEmpty)
        #expect(try SoundFinder.find(samples: [Float](repeating: 0, count: 48_000)).isEmpty)
        #expect(try SoundFinder.find(samples: []).isEmpty)
    }

    /// A gliding harmonic stack, like a spoken vowel.
    @Test func voiceIsASoundButNotATone() throws {
        var sound = SyntheticSound(seconds: 3)
        sound.noise(-70)
        for h in 1...20 {
            var phase = 0.0
            for i in 48_000..<76_800 {
                let t = Double(i - 48_000) / 48_000
                phase += 2 * .pi * Double(h) * (120 + 40 * t) / 48_000
                sound.samples[i] += Float(0.02 / Double(h).squareRoot() * min(1, t * 20) * sin(phase))
            }
        }
        let sounds = try SoundFinder.find(samples: sound.samples)
        #expect(!sounds.isEmpty)
        #expect(sounds.allSatisfy { $0.toneHz == nil }, "\(sounds)")
    }
}
