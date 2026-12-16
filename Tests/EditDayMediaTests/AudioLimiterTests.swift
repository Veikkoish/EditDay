import Foundation
import Testing
@testable import EditDayMedia

@Suite("Audio Limiter")
struct AudioLimiterTests {
    /// Speech-like test material: a modulated multi-tone with a loud burst after silence.
    static func material(peakDBTP: Double, sampleRate: Double = 48_000) -> [Float] {
        let n = Int(4 * sampleRate)
        var x = (0..<n).map { i -> Float in
            let t = Double(i) / sampleRate
            let env = 0.6 + 0.4 * sin(2 * .pi * 3 * t)
            return Float(env * (0.5 * sin(2 * .pi * 220 * t) + 0.3 * sin(2 * .pi * 3_100 * t + 1)
                + 0.2 * sin(2 * .pi * 11_900 * t + 0.4)))
        }
        // 0.5 s of silence, then a 30 ms burst at 12 kHz (inter-sample peaks), then the tones resume.
        let silence = Int(2 * sampleRate)..<Int(2.5 * sampleRate)
        for i in silence { x[i] = 0 }
        for i in Int(2.5 * sampleRate)..<Int(2.53 * sampleRate) {
            x[i] = Float(1.5 * sin(2 * .pi * 12_000 * Double(i) / sampleRate + .pi / 4))
        }
        let tp = LoudnessMeter.measure(samples: x, sampleRate: sampleRate, channels: 1).truePeakDBTP
        let scale = Float(pow(10, (peakDBTP - tp) / 20))
        return x.map { $0 * scale }
    }

    @Test(arguments: [-1.0, -2.0])
    func monoOverCeilingIsLimited(ceiling: Double) {
        var x = Self.material(peakDBTP: ceiling + 6)
        let clock = ContinuousClock()
        let elapsed = clock.measure { Limiter.process(&x, sampleRate: 48_000, ceilingDBTP: ceiling) }
        let out = LoudnessMeter.measure(samples: x, sampleRate: 48_000, channels: 1)
        print("Limiter 4 s mono: \(elapsed), out \(out)")
        #expect(out.truePeakDBTP <= ceiling + 0.1, "\(out)")
        #expect(out.truePeakDBTP >= ceiling - 1, "over-limited: \(out)")
    }

    @Test func stereoIsLinkedAndLimited() {
        let left = Self.material(peakDBTP: 5)
        let right = left.map { $0 * 0.25 }
        var x = dspInterleave(left, right)
        Limiter.process(&x, sampleRate: 48_000, channels: 2, ceilingDBTP: -1)
        let out = LoudnessMeter.measure(samples: x, sampleRate: 48_000, channels: 2)
        #expect(out.truePeakDBTP <= -0.9, "\(out)")
        // Linked: the channel ratio is preserved.
        for i in stride(from: 0, to: x.count, by: 4_802) where abs(x[i]) > 1e-4 {
            #expect(abs(x[i + 1] / x[i] - 0.25) < 1e-3)
        }
    }

    @Test func materialUnderCeilingIsUntouched() {
        let original = Self.material(peakDBTP: -3)
        var x = original
        Limiter.process(&x, sampleRate: 48_000, ceilingDBTP: -1)
        #expect(x == original)
    }
}
