import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct PrecisionSessionTests {
    @Test func stalePrecision() async throws {
        let fixture = try SessionFixture()
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let before = await session.snapshot
        let cut = try #require(TimelineBuilder.effectiveCuts(before.project).first)
        let edit = PrecisionEdit.split(.picture(cut.id), 1)
        let after = try await session.applyPrecision(edit, base: EditBase(before))
        #expect(after.version == before.version + 1)
        do {
            try await session.applyPrecision(edit, base: EditBase(before))
            Issue.record("Expected stale edit rejection")
        } catch {
            #expect(error == ProjectSession.staleEdit)
        }
        #expect(await session.snapshot.version == after.version)
    }
}
