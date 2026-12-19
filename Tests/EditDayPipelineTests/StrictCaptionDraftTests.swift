import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct StrictCaptionDraftTests {
    @Test func submittedTextAppearsAfterReopen() async throws {
        let f = try SessionFixture()
        let session = try await ProjectSession.open(f.dir, watch: false)
        let state = await session.state()
        let card = try #require(state.content.inputs.detailed.cards.first)
        _ = try await session.setCaptionText(card: 0, text: "Submitted caption",
            wordsDigest: state.content.wordsDigest, start: card.start, end: card.end, expected: state.base)
        #expect(await session.content.captions.contains { $0.text == "Submitted caption" })
        await session.close()
        let reopened = try await ProjectSession.open(f.dir, watch: false)
        #expect(await reopened.content.captions.contains { $0.text == "Submitted caption" })
        await reopened.close()
    }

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
