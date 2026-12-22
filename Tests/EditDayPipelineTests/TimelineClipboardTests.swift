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
        let clipboard = try await session.copyOverlays(ids: ["c2", "c1"])
        let encoded = try JSONEncoder().encode(clipboard)
        #expect(try JSONDecoder().decode(TimelineClipboard.self, from: encoded) == clipboard)
        let after = try await session.pasteOverlays(clipboard, at: 3, expected: EditBase(before))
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
        let clipboard = try await session.copyOverlays(ids: ["c1"])
        let after = try await session.pasteOverlays(clipboard, at: 3, expected: EditBase(await session.snapshot))
        #expect(abs((after.project.cutaways.last?.manualRange?.lowerBound ?? 0) - 3) < 1e-8)
        #expect(await session.content.timeline.cutaways.count == 3)
    }

    @Test func staleLockedAndOutOfBoundsRejectWholePaste() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let clipboard = try await session.copyOverlays(ids: ["c1", "c2"])
        await #expect(throws: PipelineError.self) {
            _ = try await session.pasteOverlays(clipboard, at: 5.5, expected: EditBase(before))
        }
        var state = EditorTrackState()
        state.locked = [1]
        try state.save(directory: f.dir)
        await #expect(throws: PipelineError.self) {
            _ = try await session.pasteOverlays(clipboard, at: 3, expected: EditBase(before))
        }
        #expect(await session.snapshot == before)
        state.locked = []
        try state.save(directory: f.dir)
        let after = try await session.setAudioMix(ProjectAudio(), expected: EditBase(before))
        do {
            _ = try await session.pasteOverlays(clipboard, at: 3, expected: EditBase(before))
            Issue.record("Expected stale edit")
        } catch { #expect(error == ProjectSession.staleEdit) }
        #expect(await session.snapshot == after)
    }

    @Test func missingAndForeignSelectionsAreRejected() async throws {
        let f = try fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        await #expect(throws: PipelineError.self) { _ = try await session.copyOverlays(ids: []) }
        await #expect(throws: PipelineError.self) { _ = try await session.copyOverlays(ids: ["missing"]) }
        var clipboard = try await session.copyOverlays(ids: ["c1"])
        clipboard.originProjectID = "another-project"
        let base = EditBase(await session.snapshot)
        await #expect(throws: PipelineError.self) {
            _ = try await session.pasteOverlays(clipboard, at: 3, expected: base)
        }
    }
}
