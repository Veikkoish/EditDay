import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct TimelineClipboardTests {
    private func fixture() throws -> SessionFixture {
        let f = try SessionFixture()
        try f.store.mutate(command: "test-overlays") { project in
            var a = Cutaway(id: "c1", start: .t(0.2), end: .t(1), kind: .video,
                            asset: "assets/video/test.mov", params: .object(["in": .int(2)]))
            a.manualRange = 0.2...1
            a.mediaOffset = 0.4
            a.includeAudio = true
            var b = Cutaway(id: "c2", start: .t(1.2), end: .t(2), kind: .photo, asset: "assets/photo/test.png")
            b.lane = 1
            b.manualRange = 1.2...2
            project.cutaways = [a, b]
            return "overlays"
        }
        return f
    }

    @Test func pastePreservesRelativePlacementAndUndoesTogether() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let clipboard = try await session.copy([.graphic("c2"), .graphic("c1")])
        let encoded = try JSONEncoder().encode(clipboard)
        #expect(try JSONDecoder().decode(TimelineClipboard.self, from: encoded) == clipboard)
        let after = try await session.paste(clipboard, at: 3, expected: EditBase(before))
        #expect(after.version == before.version + 1)
        let copies = Array(after.project.cutaways.suffix(2))
        #expect(copies.count == 2 && Set(copies.map(\.id)).count == 2)
        #expect(copies[0].lane == 0 && copies[1].lane == 1)
        #expect(abs((copies[0].manualRange?.lowerBound ?? 0) - 3) < 1e-8)
        #expect(abs((copies[1].manualRange?.lowerBound ?? 0) - 4) < 1e-8)
        #expect(copies[0].mediaOffset == 0.4 && copies[0].includeAudio == true)
        #expect(copies[0].params == before.project.cutaways[0].params)
        let undone = try await session.undo()
        #expect(undone.project.cutaways == before.project.cutaways)
    }

    @Test func pasteWorksOverAGapInTheMainTrack() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "gap") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2.5, outputStart: 0), Cut(id: "c2", source: "a", in: 3, out: 6, outputStart: 5)]
            return "gap"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let clipboard = try await session.copy([.graphic("c1")])
        let after = try await session.paste(clipboard, at: 3, expected: EditBase(await session.snapshot))
        #expect(abs((after.project.cutaways.last?.manualRange?.lowerBound ?? 0) - 3) < 1e-8)
        #expect(await session.content.timeline.cutaways.count == 3)
    }

    @Test func staleLockedAndOutOfBoundsRejectWholePaste() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let clipboard = try await session.copy([.graphic("c1"), .graphic("c2")])
        await #expect(throws: PipelineError.self) {
            _ = try await session.paste(clipboard, at: 5.5, expected: EditBase(before))
        }
        var state = EditorTrackState()
        state.locked = [1]
        try state.save(directory: f.dir)
        await #expect(throws: PipelineError.self) {
            _ = try await session.paste(clipboard, at: 3, expected: EditBase(before))
        }
        #expect(await session.snapshot == before)
        state.locked = []
        try state.save(directory: f.dir)
        let after = try await session.setAudioMix(ProjectAudio(), expected: EditBase(before))
        do {
            _ = try await session.paste(clipboard, at: 3, expected: EditBase(before))
            Issue.record("Expected stale edit")
        } catch { #expect(error == ProjectSession.staleEdit) }
        #expect(await session.snapshot == after)
    }

    @Test func missingAndForeignSelectionsAreRejected() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        await #expect(throws: PipelineError.self) { _ = try await session.copy([]) }
        await #expect(throws: PipelineError.self) { _ = try await session.copy([.graphic("missing")]) }
        var clipboard = try await session.copy([.graphic("c1")])
        clipboard.originProjectID = "another-project"
        let base = EditBase(await session.snapshot)
        await #expect(throws: PipelineError.self) {
            _ = try await session.paste(clipboard, at: 3, expected: base)
        }
    }

    @Test func aClipOfV1IsInsertedAtThePlayhead() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "clips") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 3, out: 6)]
            p.cuts[0].transform = OverlayTransform(scale: 0.5)
            return "clips"
        }
        let session = try await ProjectSession.open(f.dir, watch: false), before = await session.snapshot
        let clipboard = try await session.copy([.picture("c1"), .graphic("c2")])
        #expect(try JSONDecoder().decode(TimelineClipboard.self, from: JSONEncoder().encode(clipboard)) == clipboard)
        let after = try await session.paste(clipboard, at: 3, expected: EditBase(before))
        // Second clip divided at 3 s, the copy between its halves, with its look.
        #expect(after.project.cuts.map { [$0.in, $0.out] } == [[0, 2], [3, 4], [0, 2], [4, 6]])
        #expect(Set(after.project.cuts.map(\.id)).count == 4 && after.project.cuts[2].transform?.scale == 0.5)
        #expect(await session.content.duration == 7)
        #expect(abs((after.project.cutaways.last?.manualRange?.lowerBound ?? 0) - 4.2) < 1e-6)
        #expect(after.version == before.version + 1)
        #expect(try await session.undo().project.cuts == before.project.cuts)
    }

    @Test func cuttingEverythingAndPastingBringsItBack() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "clips") { p in
            p.cutaways = []
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 3, out: 6)]
            return "clips"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let targets: Set<PrecisionTarget> = [.picture("c1"), .picture("c2")]
        let clipboard = try await session.copy(targets)
        let emptied = try await session.applyPrecision(.deleteMany(targets), base: EditBase(await session.snapshot))
        #expect(emptied.project.cuts.isEmpty)
        let back = try await session.paste(clipboard, at: 0, expected: EditBase(emptied))
        #expect(back.project.cuts.map { [$0.in, $0.out] } == [[0, 2], [3, 6]] && back.project.timelineCleared == nil)
    }

    @Test func soundIsPastedWhereThePlayheadIs() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        var music = ProjectAudioTrack(id: UUID(), name: "music", asset: "assets/audio/m.wav", referenceSource: nil, offset: 1)
        (music.trimIn, music.trimOut) = (0.5, 1.5)
        let linked = ProjectAudioTrack(id: UUID(), name: "mic", asset: "assets/audio/mic.wav", referenceSource: "a", offset: 0)
        let tracks = [music, linked]
        try f.store.mutate(command: "sound") { p in
            var mix = ProjectAudio()
            mix.tracks = tracks
            p.audioMix = mix
            return "sound"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let clipboard = try await session.copy([.audio(music.id)])
        let after = try await session.paste(clipboard, at: 4, expected: EditBase(await session.snapshot))
        let copy = try #require(after.project.audioMix?.tracks.last)
        #expect(after.project.audioMix?.tracks.count == 3 && copy.id != music.id && copy.offset == 3.5 && copy.trimIn == 0.5)
        await #expect(throws: PipelineError.self) { _ = try await session.copy([.audio(linked.id)]) }
    }

    /// Where the copied clip still lies, the copy takes the other graphics track; an explicit track is strict.
    @Test func aTakenTrackGivesWayToAFreeOne() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), base = EditBase(await session.snapshot)
        let clipboard = try await session.copy([.graphic("c1")])
        await #expect(throws: PipelineError.self) { _ = try await session.paste(clipboard, at: 0.2, lane: 0, expected: base) }
        let after = try await session.paste(clipboard, at: 0.2, expected: base)
        #expect(after.project.cutaways.last?.lane == 1)
    }

    /// Everything keeps its place over the clip it was copied with.
    @Test func aMixedPasteStaysInStep() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        let music = ProjectAudioTrack(id: UUID(), name: "music", asset: "assets/audio/m.wav", referenceSource: nil, offset: 0.5)
        try f.store.mutate(command: "clips") { p in
            p.cuts = [Cut(id: "k1", source: "a", in: 0, out: 1), Cut(id: "k2", source: "a", in: 1, out: 3), Cut(id: "k3", source: "a", in: 3, out: 6)]
            p.cutaways[0].manualRange = 0...0.8
            p.cutaways[1].manualRange = 3.5...4
            var mix = ProjectAudio()
            mix.tracks = [music]
            p.audioMix = mix
            return "clips"
        }
        let session = try await ProjectSession.open(f.dir, watch: false), base = EditBase(await session.snapshot)
        func starts(_ s: ProjectSnapshot) -> [Double] { s.project.cutaways.dropFirst(2).map { (($0.manualRange?.lowerBound ?? -1) * 1000).rounded() / 1000 } }
        // A title and music from before the clip.
        let early = try await session.copy([.picture("k2"), .graphic("c1"), .audio(music.id)])
        await #expect(throws: PipelineError.self) { _ = try await session.paste(early, at: 0, expected: base) }
        let after = try await session.paste(early, at: 6, expected: base)
        #expect(starts(after) == [5] && after.project.audioMix?.tracks.last?.offset == 5.5)
        // Still playing where the copy starts: another row.
        let tracks = try #require(after.project.audioMix?.tracks)
        #expect(AudioLanes.rows(tracks, map: TimelineMap(cuts: after.project.cuts)).count == 2)
        let back = try await session.undo()
        // The gap between two clips closes, and the title follows the second.
        let apart = try await session.copy([.picture("k1"), .picture("k3"), .graphic("c2")])
        #expect(starts(try await session.paste(apart, at: 6, expected: EditBase(back))) == [7.5])
    }
}
