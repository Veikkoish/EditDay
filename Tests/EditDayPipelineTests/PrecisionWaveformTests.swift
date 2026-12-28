import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct PrecisionWaveformTests {
    @Test func sourcePeaksAndNoAudio() async throws {
        let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("EditDayMediaTests/Fixtures")
        let tone = await LinkedWaveform.decode(fixtures.appendingPathComponent("rotated.mp4"))
        #expect(abs(tone.count - LinkedWaveform.rate) <= 6)
        #expect((tone.max() ?? 0) > 10)
        let silent = await LinkedWaveform.decode(fixtures.appendingPathComponent("alpha64.mov"))
        #expect(silent.isEmpty)
    }

    /// Peaks that count the seconds of the file.
    private let seconds = (0..<20 * LinkedWaveform.rate).map { UInt8($0 / LinkedWaveform.rate) }

    /// A clip at double speed showed the sound of its first half, stretched over all of it.
    @Test func waveformsFollowTheSpeedOfTheirClip() throws {
        var segment = RenderTimeline.Segment(sourceId: "a", sourceIn: 4, sourceOut: 10, outputStart: 1)
        segment.speed = 2
        let span = try #require(WaveformSpan(segment))
        #expect(span.range == 1..<4)
        #expect(span.peak(seconds, from: 1, to: 1.1) == 4)
        #expect(span.peak(seconds, from: 3.8, to: 3.9) == 9)
        #expect(span.peak(seconds, from: 3.99, to: 9) == 9)
        segment.includeAudio = false
        #expect(WaveformSpan(segment) == nil)
    }

    @Test func aRampIsDrawnWhereItPlays() throws {
        var cut = Cut(id: "c", source: "a", in: 4, out: 10)
        cut.ramp = SpeedRampPreset.slowMiddle.ramp(from: 4, to: 10)
        let entry = TimelineMap(cuts: [Cut(id: "b", source: "a", in: 0, out: 1), cut]).entries[1]
        var segment = RenderTimeline.Segment(sourceId: "a", sourceIn: 4, sourceOut: 10, outputStart: 1, includeAudio: nil)
        segment.ramp = cut.ramp
        let track = ProjectAudioTrack(id: UUID(), name: "mic", asset: "assets/audio/m.wav", referenceSource: "a", offset: 1.5)
        let linked = WaveformSpan.spans(of: track, duration: 7, entries: [entry])
        #expect(linked.count == 1 && abs((linked.first?.range.upperBound ?? 0) - entry.output(atSource: 8.5)) < 1e-9)
        for (span, offset) in [(try #require(WaveformSpan(segment)), 0.0), (try #require(linked.first), 1.5)] {
            for time in stride(from: span.range.lowerBound, through: span.range.upperBound, by: 0.31) {
                let second = span.recording(at: time)
                #expect(abs(second + offset - entry.source(atOutput: time)) < 1e-9)
                #expect(abs(span.time(ofRecording: second) - time) < 1e-9)
            }
        }
    }

    @Test func linkedSoundIsDrawnWhereItPlays() {
        var track = ProjectAudioTrack(id: UUID(), name: "mic", asset: "assets/audio/m.wav", referenceSource: "a", offset: 1)
        var entry = TimelineMap(cuts: [Cut(id: "c", source: "a", in: 4, out: 10)]).entries[0]
        entry.pace = Pace(speed: 2)
        let spans = WaveformSpan.spans(of: track, duration: 8, entries: [entry])
        // The recording ends at 9 s of the camera's time, 2.5 s into the clip.
        #expect(spans == [WaveformSpan(range: 0..<2.5, audioAt: 3, pace: Pace(speed: 2))])
        track.trimIn = 5
        #expect(WaveformSpan.spans(of: track, duration: 8, entries: [entry]) == [WaveformSpan(range: 1..<2.5, audioAt: 5, pace: Pace(speed: 2))])
        track.referenceSource = nil
        track.trimIn = 2
        #expect(WaveformSpan.spans(of: track, duration: 8, entries: [entry]) == [WaveformSpan(range: 3..<9, audioAt: 2)])
    }
}
