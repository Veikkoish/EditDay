import Testing
@testable import EditDayCore

@Suite struct PlaybackSeekTests {
    @Test func resolvesOnlyFinitePositionsAndDurations() {
        #expect(PlaybackSeek.seconds(fraction: 0.75, duration: 80) == 60)
        #expect(PlaybackSeek.seconds(fraction: -1, duration: 80) == 0)
        #expect(PlaybackSeek.seconds(fraction: 2, duration: 80) == 80)
        #expect(PlaybackSeek.seconds(fraction: .nan, duration: 80) == nil)
        #expect(PlaybackSeek.seconds(fraction: 0.5, duration: .infinity) == nil)
        #expect(PlaybackSeek.seconds(fraction: 0.5, duration: 0) == nil)
    }
}
