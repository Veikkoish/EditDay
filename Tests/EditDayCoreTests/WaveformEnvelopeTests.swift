import Testing
@testable import EditDayCore

@Suite struct WaveformEnvelopeTests {
    @Test func shortAndQuietClipsKeepOnlyAvailableBars() {
        #expect(WaveformEnvelope.bars([0.1, 0.2], count: 90) == [0.5, 1])
        #expect(WaveformEnvelope.bars([], count: 90).isEmpty)
        #expect(WaveformEnvelope.bars([0, 0], count: 1) == [0])
    }

    @Test func poolingPreservesPeaks() {
        #expect(WaveformEnvelope.bars([0.1, 0.8, 0.2, 0.4], count: 2) == [1, 0.5])
    }
}
