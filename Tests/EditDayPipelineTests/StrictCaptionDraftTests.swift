import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct StrictCaptionDraftTests {
    @Test func oldDraftCannotOverwriteNewCaption() async throws {
        let f = try SessionFixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let state = await session.state()
        let card = try #require(state.content.inputs.detailed.cards.first)
        let base = state.base
        let changed = try await session.setCaptionText(card: 0, text: "Newer", wordsDigest: state.content.wordsDigest,
                                                       start: card.start, end: card.end, expected: base)
        do {
            _ = try await session.setCaptionText(card: 0, text: "Old draft", wordsDigest: state.content.wordsDigest,
                                                 start: card.start, end: card.end, expected: base)
            Issue.record("Expected stale edit")
        } catch { #expect(error == ProjectSession.staleEdit) }
        #expect(await session.snapshot == changed)
    }
}
