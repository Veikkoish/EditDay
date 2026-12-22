import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct PrecisionGroupSessionTests {
    /// Three 2 s pictures and two graphics on top of the standard fixture, then an open session.
    private func opened() async throws -> (ProjectSession, SessionFixture) {
        let fixture = try SessionFixture()
        try fixture.store.mutate(command: "test-layout") { p in
            p.cuts = [Cut(id: "a", source: "a", in: 0, out: 2), Cut(id: "b", source: "a", in: 2, out: 4),
                      Cut(id: "c", source: "a", in: 4, out: 6)]
            var g = Cutaway(id: "g", start: .t(2.5), end: .t(3.5), kind: .video, asset: "clip")
            g.manualRange = 2.5...3.5
            var h = Cutaway(id: "h", start: .t(4.5), end: .t(5.5), kind: .video, asset: "clip")
            h.manualRange = 4.5...5.5
            h.lane = 1
            p.cutaways = [g, h]
            return "layout"
        }
        return (try await ProjectSession.open(fixture.dir, watch: false), fixture)
    }

    @Test func groupDeleteIsOneVersionAndUndoRestoresAll() async throws {
        let (session, fixture) = try await opened()
        defer { withExtendedLifetime(fixture) {} }
        let before = await session.snapshot
        let historyBefore = try await session.history().count
        let caption = try #require(await session.content.timeline.captions.first?.id)
        let targets: Set<PrecisionTarget> = [.picture("a"), .graphic("h"), .caption(caption)]
        let after = try await session.applyPrecision(.deleteMany(targets), base: EditBase(before))
        #expect(after.version == before.version + 1)
        #expect(try await session.history().count == historyBefore + 1)
        #expect(after.project.cuts.map(\.id) == ["b", "c"])
        #expect(after.project.cutaways.map(\.id) == ["g"])
        #expect(!(await session.content.timeline.captions.contains { $0.id == caption }))

        let undone = try await session.undo()
        #expect(undone.project.cuts == before.project.cuts)
        #expect(undone.project.cutaways == before.project.cutaways)
        #expect(undone.project.captions == before.project.captions)
        #expect(await session.content.timeline.captions.contains { $0.id == caption })
    }

    @Test func groupMoveIsOneVersionAndUndoRestoresAll() async throws {
        let (session, fixture) = try await opened()
        defer { withExtendedLifetime(fixture) {} }
        let before = await session.snapshot
        let after = try await session.applyPrecision(.moveMany([.picture("c"), .graphic("h")], by: 1), base: EditBase(before))
        #expect(after.version == before.version + 1)
        #expect(after.project.cuts.map(\.outputStart) == [0, 2, 5])
        #expect(after.project.cutaways.map(\.manualRange) == [2.5...3.5, 5.5...6.5])
        let undone = try await session.undo()
        #expect(undone.project.cuts == before.project.cuts)
        #expect(undone.project.cutaways == before.project.cutaways)
    }

    @Test func staleBaseAndInvalidSelectionAreRejected() async throws {
        let (session, fixture) = try await opened()
        defer { withExtendedLifetime(fixture) {} }
        let before = await session.snapshot
        let first = try await session.applyPrecision(.deleteMany([.picture("a")]), base: EditBase(before))
        do {
            try await session.applyPrecision(.deleteMany([.graphic("g")]), base: EditBase(before))
            Issue.record("Expected stale edit rejection")
        } catch {
            #expect(error == ProjectSession.staleEdit)
        }
        // Same version, wrong digest.
        do {
            try await session.applyPrecision(.deleteMany([.graphic("g")]),
                                             base: EditBase(version: first.version, digest: "wrong"))
            Issue.record("Expected stale digest rejection")
        } catch {
            #expect(error == ProjectSession.staleEdit)
        }
        // A target that no longer exists fails without a new version.
        await #expect(throws: PipelineError.self) {
            try await session.applyPrecision(.deleteMany([.picture("a")]), base: EditBase(first))
        }
        #expect(await session.snapshot.version == first.version)
        #expect(await session.snapshot.project.cutaways.map(\.id) == ["g", "h"])
    }

    @Test func duplicateGraphicAddsOneVersion() async throws {
        let (session, fixture) = try await opened()
        defer { withExtendedLifetime(fixture) {} }
        let before = await session.snapshot
        let after = try await session.applyPrecision(.duplicateGraphic("g", startFrame: 105), base: EditBase(before))
        #expect(after.version == before.version + 1)
        #expect(after.project.cutaways.count == 3)
        let copy = after.project.cutaways[1]
        #expect(copy.id != "g" && copy.manualRange == 3.5...4.5 && copy.lane == 0)
    }
}
