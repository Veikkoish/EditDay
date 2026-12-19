import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct OverlayTransformSessionTests {
    @Test func strictTransformAndUndo() async throws {
        let f = try SessionFixture()
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "test-overlay") { project in
            project.cutaways = [Cutaway(id: "g", start: .t(0), end: .t(2), kind: .photo, asset: "assets/a.png")]
            return "overlay"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let transform = OverlayTransform(x: 0.25, y: -0.1, scale: 0.7, opacity: 0.5)
        let after = try await session.setOverlayTransform(id: "g", transform: transform, expected: EditBase(before))
        #expect(after.version == before.version + 1)
        #expect(after.project.cutaways.first?.transform == transform)
        do {
            _ = try await session.setOverlayTransform(id: "g", transform: .init(), expected: EditBase(before))
            Issue.record("Expected stale edit")
        } catch { #expect(error == ProjectSession.staleEdit) }
        await #expect(throws: PipelineError.self) {
            _ = try await session.setOverlayTransform(id: "g", transform: .init(scale: 0), expected: EditBase(after))
        }
        let undone = try await session.undo()
        #expect(undone.project.cutaways == before.project.cutaways)
    }
}
