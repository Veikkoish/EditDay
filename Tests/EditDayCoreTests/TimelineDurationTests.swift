import Foundation
import Testing
@testable import EditDayCore

@Suite struct TimelineDurationTests {
    private func project() -> Project {
        var p = TimelineBuilderTests.project(cuts: [Cut(id: "a", source: "a", in: 0, out: 4)])
        p.timelineEnd = 15.6
        return p
    }

    private func build(_ project: Project) -> TimelineBuilder.Detailed {
        TimelineBuilder.buildDetailed(project: project, words: nil, captions: [], style: .default)
    }

    @Test func legacyTrailingEndDoesNotExtendPicture() {
        let result = build(project())
        #expect(result.timeline.duration == 4 && result.map.duration == 4)
    }

    @Test func independentAudioExtendsAndTrimsTheSequence() throws {
        var p = project()
        var track = ProjectAudioTrack(id: UUID(), name: "Music", asset: "assets/audio/song.mp3",
                                      referenceSource: nil, offset: 1)
        track.sourceDuration = 10
        var mix = ProjectAudio()
        mix.tracks = [track]
        p.audioMix = mix
        #expect(build(p).timeline.duration == 11)
        p.audioMix?.tracks[0].trimOut = 2
        #expect(build(p).timeline.duration == 4)
        p.audioMix?.tracks[0].offset = 8
        #expect(build(p).timeline.duration == 10)
        p.audioMix?.tracks[0].referenceSource = "a"
        #expect(build(p).timeline.duration == 4)
    }

    @Test func manualOverlayCanExtendPastPicture() {
        var p = project()
        var graphic = Cutaway(id: "g", start: .t(0), end: .t(1), kind: .photo, asset: "assets/g.png")
        graphic.manualRange = 3...7
        p.cutaways = [graphic]
        let result = build(p)
        #expect(result.timeline.cutaways.first?.outputEnd == 7)
        #expect(result.timeline.duration == 7)
    }

    @Test func oldAudioRecordsRemainReadable() throws {
        let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","name":"Music","asset":"assets/audio/a.wav","offset":0,"level":{"gainDB":0,"muted":false}}"#.utf8)
        var track = try JSONDecoder().decode(ProjectAudioTrack.self, from: data)
        #expect(track.sourceDuration == nil)
        track.sourceDuration = 12
        #expect(try JSONDecoder().decode(ProjectAudioTrack.self, from: JSONEncoder().encode(track)) == track)
    }
}
