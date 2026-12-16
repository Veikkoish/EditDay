import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct ExternalEditHistoryTests {
    func handEdit(_ store: ProjectStore, title: String) throws {
        let current = try store.load()
        let text = try String(contentsOf: store.projectFile, encoding: .utf8)
            .replacingOccurrences(of: "\"title\" : \"\(current.title)\"", with: "\"title\" : \"\(title)\"")
        try text.write(to: store.projectFile, atomically: true, encoding: .utf8)
        #expect(try store.load().title == title)
    }

    @Test func undoOfMutateKeepsTheHandEdit() throws {
        let fx = try SessionFixture()
        let v = try fx.store.load().version
        try handEdit(fx.store, title: "Hand")
        let saved = try fx.store.mutate(command: "style") { p in p.style = "other"; return "styled" }
        #expect(saved.version == v + 2 && saved.title == "Hand")
        #expect(try HistoryService(projectDir: fx.dir).list(limit: 2).map(\.command) == ["style", "external-edit"])
        let undone = try HistoryService(projectDir: fx.dir).undo()
        #expect(undone.project.title == "Hand" && undone.project.style != "other")
    }

    @Test func undoOfVersionSaveKeepsTheHandEdit() throws {
        let fx = try SessionFixture()
        try handEdit(fx.store, title: "Hand")
        var project = try fx.store.load()
        let v = project.version
        project.style = "other"
        #expect(try fx.store.save(project, expectedVersion: v).version == v + 2)
        #expect(try HistoryService(projectDir: fx.dir).undo().project.title == "Hand")
    }

    @Test func noExtraVersionWithoutAHandEditOrWhenTheBodyThrows() throws {
        struct Boom: Error {}
        let fx = try SessionFixture()
        let v = try fx.store.load().version
        #expect(try fx.store.mutate(command: "a") { _ in "a" }.version == v + 1)
        try handEdit(fx.store, title: "Hand")
        let count = try HistoryService(projectDir: fx.dir).entries().count
        #expect(throws: StoreError.self) { try fx.store.mutate(command: "b") { _ in throw Boom() } }
        #expect(try HistoryService(projectDir: fx.dir).entries().count == count)
    }

    @Test func snapshotsAboveTheProjectVersionDoNotChangeUndoState() async throws {
        let fx = try SessionFixture()
        try fx.store.mutate(command: "rename") { p in p.title = "Two"; return "renamed" }
        let v = try fx.store.load().version
        let expected = try HistoryService(projectDir: fx.dir).state()
        // A writer died after its history snapshot, before replacing project.json.
        let orphan = fx.store.historyDir.appendingPathComponent(ProjectStore.historyFileName(version: v + 1, command: "cut"))
        try Data(contentsOf: fx.store.projectFile).write(to: orphan)
        let session = try await ProjectSession.open(fx.dir, watch: false)
        #expect(await session.historyState == expected)
        #expect(try ShowHistory().run(projectDir: fx.dir).state == expected)
    }
}

@Suite struct StaleUIEditTests {
    func rewriteWords(_ fx: SessionFixture) throws {
        var words = SessionFixture.words
        words.insert(Word(text: "um", start: 0.1, end: 0.3), at: 0)
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: words),
                                  to: fx.dir.appendingPathComponent(TranscriptFiles.wordsFile))
    }

    @Test func staleWordsDigestIsRejectedOnFirstAttempt() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        let seen = await session.content.wordsDigest
        try rewriteWords(fx)
        await session.reload()
        let v = await session.snapshot.version
        await #expect(throws: ProjectSession.transcriptChanged) { try await session.removeWords(0...0, wordsDigest: seen) }
        await #expect(throws: ProjectSession.transcriptChanged) { try await session.restoreWords(0...0, wordsDigest: seen) }
        #expect(try fx.store.load().version == v)
    }

    @Test func staleWordsDigestIsRejectedOnRebase() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        let seen = await session.content.wordsDigest
        try rewriteWords(fx)
        try fx.store.mutate(command: "rename") { p in p.title = "External"; return "renamed" }
        await #expect(throws: ProjectSession.transcriptChanged) { try await session.removeWords(0...0, wordsDigest: seen) }
        #expect(try fx.store.load().cuts.isEmpty)
    }

    @Test func staleCaptionCardIsRejected() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        let content = await session.content
        let card = try #require(content.inputs.detailed.cards.first)
        await #expect(throws: ProjectSession.captionsChanged) {
            try await session.setCaptionText(card: 0, text: "x", wordsDigest: content.wordsDigest,
                                             start: card.start, end: card.end - 0.3)
        }
        await #expect(throws: ProjectSession.transcriptChanged) {
            try await session.setCaptionText(card: 0, text: "x", wordsDigest: "stale", start: card.start, end: card.end)
        }
        #expect(try fx.store.load().captions.overrides.isEmpty)
    }

    @Test func generateCaptionsGroupsWithTheProjectStyle() throws {
        let fx = try SessionFixture()
        let words = [Word(text: "abcd", start: 0, end: 0.3), Word(text: "efgh", start: 0.3, end: 0.6),
                     Word(text: "ijklmn", start: 0.6, end: 0.9)]
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: words),
                                  to: fx.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        #expect(CaptionGrouper.group(words).count == 2)
        #expect(try GenerateCaptions().run(projectDir: fx.dir).cards == 1)
    }
}

@Suite struct IngestBoundedMapTests {
    @Test func everyInputGetsItsResultInOrder() async {
        let results = await Ingest.boundedMap(Array(0..<5)) { i in
            try? await Task.sleep(for: .milliseconds(5 - i))
            return .success(i * 10)
        }
        #expect(results == [0, 10, 20, 30, 40].map { .success($0) })
    }
}
