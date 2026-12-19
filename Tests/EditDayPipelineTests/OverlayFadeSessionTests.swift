import EditDayCore
import Testing
@testable import EditDayPipeline

struct OverlayFadeSessionTests {
    @Test func fadesAreMappedStrictAndUndoable() async throws {
        let f = try SessionFixture()
        try f.store.mutate(command: "overlay") { p in
            p.cutaways = [Cutaway(id: "g", start: .t(0), end: .t(2), kind: .photo, asset: "assets/still.png")]
            return "overlay"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let after = try await session.setOverlayFades(id: "g", fades: ClipFades(fadeIn: 0.3, fadeOut: 0.5), expected: EditBase(before))
        #expect(after.version == before.version + 1)
        #expect(await session.content.timeline.cutaways.first?.fades == ClipFades(fadeIn: 0.3, fadeOut: 0.5))
        do {
            try await session.setOverlayFades(id: "g", fades: ClipFades(), expected: EditBase(before))
            Issue.record("Expected stale rejection")
        } catch { #expect(error == ProjectSession.staleEdit) }
        let undone = try await session.undo()
        #expect(undone.project.cutaways.first?.fades == nil)
    }
}
