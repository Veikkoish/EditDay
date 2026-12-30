import Foundation
import Testing
@testable import EditDayMedia

struct EffectMeterTests {
    /// Silence with bursts of a 1 kHz tone: start, length, loudness at its start and end.
    private func sound(_ seconds: Double, _ bursts: [(at: Double, length: Double, from: Float, to: Float)]) -> [Float] {
        (0..<Int(seconds * 48_000)).map { i in
            let t = Double(i) / 48_000
            guard let b = bursts.first(where: { $0.at <= t && t < $0.at + $0.length }) else { return 0 }
            return (b.from + (b.to - b.from) * Float((t - b.at) / b.length)) * Float(sin(2 * .pi * 1000 * t))
        }
    }

    @Test func silenceInFrontAndLaterCopiesAreLeftOut() throws {
        let shape = try #require(EffectMeter.shape(sound(5, [(1.2, 0.1, 0.5, 0.5), (3, 0.1, 0.5, 0.5)]), run: false))
        #expect(abs(shape.start - 1.2) < 0.006 && abs(shape.end - 1.3) < 0.01)
        #expect(abs(shape.levelDB - -9) < 0.5)
    }

    @Test func aFaintNoiseBeforeTheRealOneIsNotTaken() throws {
        let shape = try #require(EffectMeter.shape(sound(3, [(0.2, 0.1, 0.05, 0.05), (2, 0.1, 0.5, 0.5)]), run: false))
        #expect(abs(shape.start - 2) < 0.006)
    }

    @Test func aRisingSoundPeaksAtItsEnd() throws {
        let shape = try #require(EffectMeter.shape(sound(3, [(0.5, 2, 0, 0.8)]), run: false))
        #expect(abs(shape.peak - 2.5) < 0.05 && shape.start < 0.7)
    }

    @Test func aRunOfSoundsStaysTogether() throws {
        let keys = (0..<6).map { (at: 0.5 + Double($0) * 0.4, length: 0.05, from: Float(0.4), to: Float(0.4)) }
        let run = try #require(EffectMeter.shape(sound(4, keys), run: true)), one = try #require(EffectMeter.shape(sound(4, keys), run: false))
        #expect(abs(run.end - 2.55) < 0.01 && abs(one.end - 0.55) < 0.01)
    }

    @Test func silenceHasNoShape() { #expect(EffectMeter.shape([Float](repeating: 0, count: 48_000), run: false) == nil && EffectMeter.shape([], run: false) == nil) }
}
