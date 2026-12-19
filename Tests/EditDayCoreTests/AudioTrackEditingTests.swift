import Foundation
import Testing
@testable import EditDayCore

@Suite struct AudioTrackEditingTests {
    private func track() -> ProjectAudioTrack {
        ProjectAudioTrack(id: UUID(), name: "Music", asset: "assets/audio/song.mp3", referenceSource: nil, offset: 2)
    }

    @Test func trimsInRecordingTimeWithoutMovingOffset() throws {
        let original = track()
        let grid = FrameGrid(fps: 30)
        let trimmed = try AudioTrackEditing.trim(original, edge: .start, frame: 120, duration: 10, grid: grid)
        #expect(trimmed.offset == 2 && trimmed.trimIn == 2)
        let end = try AudioTrackEditing.trim(trimmed, edge: .end, frame: 210, duration: 10, grid: grid)
        #expect(end.trimOut == 5 && end.isTrimValid)
    }

    @Test func splitsPreservingAudioSettings() throws {
        var original = track()
        original.trimIn = 1
        original.trimOut = 8
        original.attribution = "Artist"
        original.level.muted = true
        let (left, right) = try AudioTrackEditing.split(original, frame: 150, duration: 10, grid: FrameGrid(fps: 30))
        #expect(left.id == original.id && right.id != original.id)
        #expect(left.trimOut == 3 && right.trimIn == 3 && right.trimOut == 8)
        #expect(right.offset == original.offset && right.attribution == "Artist" && right.level.muted)
    }

    @Test func linkedAudioCannotBeTrimmedOrSplit() {
        let linked = ProjectAudioTrack(id: UUID(), name: "Mic", asset: "assets/audio/m.wav", referenceSource: "a", offset: 0)
        #expect(throws: AudioTrackEditing.Failure.self) {
            try AudioTrackEditing.trim(linked, edge: .start, frame: 30, duration: 10, grid: FrameGrid(fps: 30))
        }
        #expect(throws: AudioTrackEditing.Failure.self) {
            try AudioTrackEditing.split(linked, frame: 30, duration: 10, grid: FrameGrid(fps: 30))
        }
    }

    @Test func deletingAudioLeavesOtherTracks() throws {
        var project = TimelineBuilderTests.project(cuts: [Cut(id: "a", source: "a", in: 0, out: 5)])
        let a = track(), b = track()
        var mix = ProjectAudio()
        mix.tracks = [a, b]
        project.audioMix = mix
        let timeline = TimelineBuilder.build(project: project, words: nil, captions: [], style: .default)
        _ = try PrecisionGroup.apply(.delete(.audio(a.id)), project: &project, timeline: timeline)
        #expect(project.audioMix?.tracks.map(\.id) == [b.id])
    }
}
