import AVFoundation
import EditDayCore
import Testing
@testable import EditDayMedia

struct ProjectAudioMixTests {
    @Test func linkedMicFollowsCutsAndIndependentTrackTrimsNegativeOffset() async throws {
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 0.5, outputStart: 0),
            .init(sourceId: "a", sourceIn: 1, sourceOut: 1.5, outputStart: 0.5)
        ], captions: [], cutaways: [])
        var audio = ProjectAudio()
        audio.camera.muted = true
        var mic = ProjectAudioTrack(id: UUID(), name: "Mic", asset: source.lastPathComponent,
                                    referenceSource: "a", offset: 0.25)
        mic.level.gainDB = -6
        var music = ProjectAudioTrack(id: UUID(), name: "Music", asset: source.lastPathComponent,
                                      referenceSource: nil, offset: -0.25)
        music.level.muted = true
        audio.tracks = [mic, music]
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: UUID(),
                                                      audio: audio, projectDir: source.deletingLastPathComponent())
        let tracks = built.audioTracks
        try #require(tracks.count == 3)
        let linked = try #require(tracks[1] as? AVCompositionTrack)
        let free = try #require(tracks[2] as? AVCompositionTrack)
        let linkedMappings = try await linked.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
        #expect(linkedMappings.map { $0.source.start.seconds } == [0, 0.75])
        #expect(linkedMappings.map { $0.target.start.seconds } == [0.25, 0.5])
        let freeMappings = try await free.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
        #expect(freeMappings.map { $0.source.start.seconds } == [0.25])
        #expect(freeMappings.map { $0.target.start.seconds } == [0])
        let samples = try await AudioPass.read(built, frames: 48000)
        let silent = samples.prefix(9600 * built.audioChannels)
        #expect(silent.allSatisfy { abs($0) < 0.0001 })
        #expect(samples.contains { abs($0) > 0.005 })
        let mix = try #require(built.audioMix())
        for (index, volume) in [Float(0), mic.level.volume, 0].enumerated() {
            let parameters = try #require(mix.inputParameters.first { $0.trackID == tracks[index].trackID })
            var start: Float = -1
            #expect(parameters.getVolumeRamp(for: .zero, startVolume: &start, endVolume: nil, timeRange: nil))
            #expect(abs(start - volume) < 0.0001)
        }
    }

    @Test func linkedMicPlaysAtTheSpeedOfItsClips() async throws {
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0, includeAudio: nil, speed: 2),
            .init(sourceId: "a", sourceIn: 1, sourceOut: 1.5, outputStart: 0.5),
        ], captions: [], cutaways: [])
        var mic = ProjectAudioTrack(id: UUID(), name: "Mic", asset: source.lastPathComponent, referenceSource: "a", offset: 0.25)
        mic.fades = ClipFades(fadeIn: 0.5, fadeOut: 0)
        var audio = ProjectAudio()
        audio.tracks = [mic]
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: UUID(),
                                                      audio: audio, projectDir: source.deletingLastPathComponent())
        let linked = try #require(built.audioTracks.last as? AVCompositionTrack)
        let mappings = try await linked.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
        #expect(mappings.map { $0.source.start.seconds } == [0, 0.75])
        #expect(mappings.map { $0.target.start.seconds } == [0.125, 0.5])
        #expect(mappings.map { $0.target.duration.seconds } == [0.375, 0.25])  // the recording ends after 1 s
        // The recording's half-second fade in is over after a quarter second of the sped-up clip.
        let ramp = try #require(CompositionBuilder.fadeRamps(mic.fades, asset: CMTimeRange(start: .zero, end: CMTime(value: 2, timescale: 1)),
            sourceStart: .zero, sourceEnd: CMTime(value: 1, timescale: 1), outputStart: .zero, speed: 2).first)
        #expect(ramp.range.duration.seconds == 0.25 && ramp.end == 1)
    }
}
