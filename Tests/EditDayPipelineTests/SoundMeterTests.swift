import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct SoundMeterTests {
    private func sound(_ peak: UInt8, gain: Double = 0, muted: Bool = false) -> SoundMeter.Sound {
        var level = TrackLevel()
        (level.gainDB, level.muted) = (gain, muted)
        return .init(spans: [WaveformSpan(range: 1..<2, audioAt: 0)], peaks: Array(repeating: peak, count: 200), level: level)
    }

    @Test func showsTheLoudestSoundAtTheMoment() {
        #expect(SoundMeter.reading([sound(255)], at: 1.5) == 1)
        #expect(SoundMeter.reading([sound(255)], at: 0.5) == 0)
        #expect(SoundMeter.reading([sound(255, muted: true)], at: 1.5) == 0)
        #expect(abs(SoundMeter.reading([sound(255, gain: -24), sound(10, gain: -60)], at: 1.5) - 0.5) < 0.001)
        #expect(SoundMeter.reading([], at: 1.5) == 0)
    }
}
