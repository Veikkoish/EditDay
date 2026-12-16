import Foundation
import Testing
@testable import EditDayMedia

func dspSine(frequency: Double, amplitudeDB: Double, seconds: Double, sampleRate: Double = 48_000,
          phase: Double = 0) -> [Float] {
    let amplitude = pow(10, amplitudeDB / 20)
    let n = Int(seconds * sampleRate)
    return (0..<n).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / sampleRate + phase)) }
}

func dspInterleave(_ left: [Float], _ right: [Float]) -> [Float] {
    var out = [Float](repeating: 0, count: left.count * 2)
    for i in 0..<left.count {
        out[2 * i] = left[i]
        out[2 * i + 1] = right[i]
    }
    return out
}

@Suite("Audio Loudness")
struct AudioLoudnessTests {
    @Test func kWeightingMatchesBS1770TableAt48k() {
        let shelf = KWeighting.shelf(sampleRate: 48_000)
        #expect(abs(shelf.b0 - 1.53512485958697) < 1e-6)
        #expect(abs(shelf.b1 - -2.69169618940638) < 1e-6)
        #expect(abs(shelf.b2 - 1.19839281085285) < 1e-6)
        #expect(abs(shelf.a1 - -1.69065929318241) < 1e-6)
        #expect(abs(shelf.a2 - 0.73248077421585) < 1e-6)
        let hp = KWeighting.highPass(sampleRate: 48_000)
        #expect(abs(hp.a1 - -1.99004745483398) < 1e-6)
        #expect(abs(hp.a2 - 0.99007225036621) < 1e-6)
    }

    @Test func monoSineAtMinus20dBFSReadsMinus23LUFS() {
        let tone = dspSine(frequency: 1000, amplitudeDB: -20, seconds: 10)
        let l = LoudnessMeter.measure(samples: tone, sampleRate: 48_000, channels: 1)
        #expect(abs(l.integratedLUFS - -23.0) <= 0.1, "\(l)")
        #expect(abs(l.samplePeakDBFS - -20) < 0.01)
    }

    @Test func stereoSineAtMinus20dBFSReadsMinus20LUFS() {
        let tone = dspSine(frequency: 1000, amplitudeDB: -20, seconds: 10)
        let l = LoudnessMeter.measure(samples: dspInterleave(tone, tone), sampleRate: 48_000, channels: 2)
        #expect(abs(l.integratedLUFS - -20.0) <= 0.1, "\(l)")
    }

    @Test func otherSampleRatesAgree() {
        for rate in [44_100.0, 16_000.0, 96_000.0] {
            let tone = dspSine(frequency: 1000, amplitudeDB: -20, seconds: 5, sampleRate: rate)
            let l = LoudnessMeter.measure(samples: tone, sampleRate: rate, channels: 1)
            #expect(abs(l.integratedLUFS - -23.0) <= 0.1, "\(rate): \(l)")
        }
    }

    @Test func fullScale997HzTruePeakIsZero() {
        let tone = dspSine(frequency: 997, amplitudeDB: 0, seconds: 2)
        let l = LoudnessMeter.measure(samples: tone, sampleRate: 48_000, channels: 1)
        #expect(abs(l.truePeakDBTP) <= 0.1, "\(l)")
    }

    @Test func interSamplePeakExceedsSamplePeak() {
        // fs/4 at phase π/4: every sample is ±0.707·A, the waveform peaks halfway between samples.
        let tone = dspSine(frequency: 12_000, amplitudeDB: 0, seconds: 1, phase: .pi / 4)
        let l = LoudnessMeter.measure(samples: tone, sampleRate: 48_000, channels: 1)
        #expect(abs(l.samplePeakDBFS - -3.01) < 0.02)
        #expect(l.truePeakDBTP > l.samplePeakDBFS + 2.5, "\(l)")
        #expect(l.truePeakDBTP < 0.3)
    }

    @Test func gatingIgnoresDigitalSilence() {
        let tone = dspSine(frequency: 1000, amplitudeDB: -20, seconds: 5)
        let alone = LoudnessMeter.measure(samples: tone, sampleRate: 48_000, channels: 1)
        let withSilence = LoudnessMeter.measure(
            samples: tone + [Float](repeating: 0, count: 5 * 48_000), sampleRate: 48_000, channels: 1)
        // The 3 blocks straddling the tone/silence edge (75/50/25 % tone) still pass both gates, pulling the
        // result ≈ 0.1 LU low; ungated, 5 s of silence would read 3 LU low.
        #expect(abs(withSilence.integratedLUFS - alone.integratedLUFS) <= 0.2, "\(alone) vs \(withSilence)")
    }

    @Test func silenceIsFlooredAndFinite() throws {
        let l = LoudnessMeter.measure(samples: [Float](repeating: 0, count: 48_000), sampleRate: 48_000, channels: 1)
        #expect(l.integratedLUFS == -70)
        #expect(l.truePeakDBTP == -144 && l.samplePeakDBFS == -144)
        _ = try JSONEncoder().encode(l)
    }

    @Test func measuring115SecondsIsFast() {
        let tone = dspSine(frequency: 440, amplitudeDB: -18, seconds: 115)
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = LoudnessMeter.measure(samples: tone, sampleRate: 48_000, channels: 1) }
        print("LoudnessMeter 115 s mono 48 kHz: \(elapsed)")
        #expect(elapsed < .seconds(30))  // generous: parallel test load; this guards against pathologies only
    }

    static let simRaw = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("refs/sim/raw.mp4")

    /// Reference values computed once with ffmpeg 8 (2026-12-16):
    ///   ffmpeg -i refs/sim/raw.mp4 -vn -af ebur128=peak=true:metadata=1,ametadata=print:file=m.txt -f null -
    ///   → lavfi.r128.I = −22.489 LUFS, max lavfi.r128.true_peaks_ch0 = 0.813 (linear) = −1.80 dBTP.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: simRaw.path)))
    func simRawMatchesFFmpeg() async throws {
        let ffmpegI = -22.489
        let ffmpegTP = 20 * log10(0.813)
        let clock = ContinuousClock()
        var l = Loudness(integratedLUFS: 0, truePeakDBTP: 0, samplePeakDBFS: 0)
        let elapsed = try await clock.measure { l = try await LoudnessMeter.measure(file: Self.simRaw) }
        print("SIM raw: \(l) (ffmpeg I \(ffmpegI), TP \(ffmpegTP)) in \(elapsed)")
        #expect(abs(l.integratedLUFS - ffmpegI) <= 0.3)
        #expect(abs(l.truePeakDBTP - ffmpegTP) <= 0.3)
    }

    @Test func missingFileThrows() async {
        await #expect(throws: AudioDSPError.self) {
            _ = try await LoudnessMeter.measure(file: URL(fileURLWithPath: "/nonexistent/x.mp4"))
        }
    }
}
