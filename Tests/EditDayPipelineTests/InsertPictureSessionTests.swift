import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

struct InsertPictureSessionTests {
    @Test(.enabled(if: hasFFmpeg)) func insertionIsOneUndoAndRejectsStaleBase() async throws {
        let f = try SessionFixture(video: true)
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let file = f.dir.appendingPathComponent("media/a.mp4")
        let after = try await session.insertPicture(file: file, at: 3, expected: EditBase(before))
        #expect(after.version == before.version + 1)
        #expect(TimelineMap(cuts: after.project.cuts).duration == 12)
        do {
            try await session.insertPicture(file: file, at: 0, expected: EditBase(before))
            Issue.record("Expected stale rejection")
        } catch { #expect(error == ProjectSession.staleEdit) }
        let undone = try await session.undo()
        #expect(undone.project.cuts == before.project.cuts)
        #expect(undone.project.sources == before.project.sources)
    }
}
