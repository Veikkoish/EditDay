import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct ApplyCutListTests {
    private let track = UUID()

    private func fixture() throws -> SessionFixture {
        let fixture = try SessionFixture()
        try fixture.store.mutate(command: "test") { p in
            p.sources.append(Source(id: "b", mediaId: "sha256:y", path: "media/b.mp4", role: .broll, duration: 3))
            var mix = ProjectAudio()
            var mic = ProjectAudioTrack(id: track, name: "mic", asset: "assets/audio/mic.m4a", referenceSource: nil, offset: 1)
            mic.sourceDuration = 20
            mic.level.gainDB = -3
            mix.tracks = [mic]
            p.audioMix = mix
            return "setup"
        }
        return fixture
    }

    private func list(_ version: Int) -> CutList {
        CutList(version: version,
                cuts: [.init(source: "a", in: 3.51, out: 5.5), .init(source: "b", in: 1, out: 2), .init(source: "a", in: 0.5, out: 2)],
                audio: .init(track: track, links: [.init(source: "a", offset: -2), .init(source: "b", offset: -12)], muteCamera: true))
    }

    @Test func aSoundFileIsNotFootage() throws {
        let f = try fixture()
        try f.store.mutate(command: "t") { $0.sources[1].hasAudio = true; return "t" }
        let before = try f.store.load()
        #expect(throws: PipelineError.self) { try ApplyCutList().run(self.list(before.version), projectDir: f.dir) }
        #expect(try f.store.load() == before)
    }

    @Test func reordersCutsAndLinksTheRecordingInOneVersion() throws {
        let f = try fixture()
        let before = try f.store.load()
        let summary = try ApplyCutList().run(list(before.version), projectDir: f.dir)
        let after = try f.store.load()
        #expect(after.version == before.version + 1)
        #expect(summary.version == after.version)
        #expect(after.cuts.map(\.source) == ["a", "b", "a"])
        #expect(abs(after.cuts[0].in - 3.5) < 1e-9)  // snapped to a frame
        let mix = try #require(after.audioMix)
        #expect(mix.camera.muted)
        #expect(mix.tracks.map(\.referenceSource) == ["a", "b"])
        #expect(mix.tracks.map(\.offset) == [-2, -12])
        #expect(mix.tracks[0].id == track && mix.tracks[1].id != track)
        #expect(mix.tracks.allSatisfy { $0.level.gainDB == -3 && $0.sourceDuration == 20 })
        // The old independent recording must not keep the timeline long.
        let timeline = TimelineBuilder.build(project: after, words: nil, captions: nil, style: CaptionStyle())
        #expect(abs(timeline.duration - 4.5) < 1e-6)
    }

    @Test func relinkingTheSameRecordingDoesNotDoubleIt() throws {
        let f = try fixture()
        let version = try f.store.load().version
        _ = try ApplyCutList().run(list(version), projectDir: f.dir)
        _ = try ApplyCutList().run(list(version + 1), projectDir: f.dir)
        #expect(try f.store.load().audioMix?.tracks.map(\.referenceSource) == ["a", "b"])
    }

    @Test func dryRunAndBadListsWriteNothing() throws {
        let f = try fixture()
        let before = try f.store.load()
        #expect(try ApplyCutList().run(list(before.version), dryRun: true, projectDir: f.dir).version == nil)
        var bad: [CutList] = [list(before.version - 1), CutList(version: before.version, cuts: [])]
        bad.append(CutList(version: before.version, cuts: [.init(source: "nope", in: 0, out: 1)]))
        bad.append(CutList(version: before.version, cuts: [.init(source: "b", in: 0, out: 9)]))
        bad.append(CutList(version: before.version, cuts: [.init(source: "b", in: 2, out: 1)]))
        var unknown = list(before.version)
        unknown.audio?.track = UUID()
        bad.append(unknown)
        for item in bad {
            #expect(throws: PipelineError.self) { try ApplyCutList().run(item, projectDir: f.dir) }
        }
        #expect(try f.store.load() == before)
    }
}
