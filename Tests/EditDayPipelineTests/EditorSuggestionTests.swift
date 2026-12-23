import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct EditorSuggestionTests {
    private func word(_ index: Int, _ text: String, _ start: Double, _ end: Double, kept: Bool = true) -> TranscriptWord {
        TranscriptWord(index: index, text: text, sourceStart: start + 10, sourceEnd: end + 10,
                       kept: kept, outputStart: kept ? start : nil, outputEnd: kept ? end : nil)
    }

    @Test func emptyAndDeterministic() {
        #expect(EditorSuggestions.candidates(words: []).isEmpty)
        let words = [word(0, "Um,", 0, 0.2), word(1, "uh", 0.3, 0.4, kept: false),
                     word(2, "important", 1.2, 1.5)]
        let result = EditorSuggestions.candidates(words: words)
        #expect(result == EditorSuggestions.candidates(words: words))
        #expect(result.contains { $0.kind == .filler && $0.wordIndices == [0] })
        #expect(!result.contains { $0.wordIndices?.contains(1) == true })
        #expect(result.contains { $0.kind == .pause && abs($0.start - 0.32) < 0.001 && abs($0.end - 1.08) < 0.001 })
        #expect(result.contains { $0.kind == .emphasis && $0.start == 1.2 })
    }

    /// The list used to stop at 30 before pauses between clips were taken out, and nothing after that could be accepted.
    @Test func onlyThePreviewIsBounded() async throws {
        let f = try SessionFixture()
        let words = (0..<40).map { Word(text: "um", start: Double($0) * 0.14, end: Double($0) * 0.14 + 0.1) }
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: words), to: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        let preview = try EditorSuggestions.preview(projectDir: f.dir)
        let session = try await ProjectSession.open(f.dir, watch: false)
        let all = EditorSuggestions.list(await session.content)
        #expect(all.count == 41 && preview.suggestions == Array(all.prefix(30)) && preview.more == 11)
        let last = try #require(all.last)
        _ = try await session.acceptSuggestion(id: last.id, expected: await session.state().base, wordsDigest: try #require(preview.wordsDigest))
        #expect(EditorSuggestions.list(await session.content).count == 40)
    }

    @Test func dismissedOnesStayAwayThroughEditsAndComeBackWithUndo() async throws {
        let f = try SessionFixture()
        var words = SessionFixture.words
        words[0].text = "um"
        words[5].text = "never"
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: words), to: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        let session = try await ProjectSession.open(f.dir, watch: false)
        func list() async -> [EditorSuggestion] { EditorSuggestions.list(await session.content) }
        func kinds() async -> [EditorSuggestion.Kind] { await list().map(\.kind) }
        #expect(await kinds() == [.filler, .hook, .pause, .emphasis])
        let digest = try #require(await session.content.wordsDigest), before = await session.content
        func dismiss(_ kind: EditorSuggestion.Kind) async throws {
            let id = try #require(await list().first { $0.kind == kind }).id
            try await session.dismissSuggestion(id: id, expected: await session.state().base, wordsDigest: digest)
        }
        try await dismiss(.pause)
        #expect(await kinds() == [.filler, .hook, .emphasis])
        let hidden = await session.content
        #expect(hidden.differsOnlyInSuggestions(from: before) && hidden.timeline == before.timeline)
        try await dismiss(.emphasis)
        // The pause plays earlier once the filler is gone, and is still the one that was dismissed.
        let filler = try #require(await list().first { $0.kind == .filler })
        try await session.acceptSuggestion(id: filler.id, expected: await session.state().base, wordsDigest: digest)
        #expect(await kinds() == [.hook])
        let shorter = await session.content
        #expect(!shorter.differsOnlyInSuggestions(from: before))
        _ = try await session.undo()
        _ = try await session.undo()
        #expect(await kinds() == [.filler, .hook, .emphasis])
        try await session.restoreSuggestions(expected: await session.state().base)
        #expect(await kinds() == [.filler, .hook, .pause, .emphasis])
        #expect(try f.store.load().dismissedSuggestions == nil)
        await #expect(throws: PipelineError.self) { try await session.restoreSuggestions(expected: await session.state().base) }
    }

    @Test func acceptingPauseIsExplicitStrictAndUndoable() async throws {
        let f = try SessionFixture()
        let preview = try EditorSuggestions.preview(projectDir: f.dir)
        let suggestion = try #require(preview.suggestions.first { $0.kind == .pause })
        let before = try f.store.load()
        #expect(before.version == preview.version)
        let session = try await ProjectSession.open(f.dir, watch: false)
        let digest = try #require(preview.wordsDigest)
        let base = EditBase(version: preview.version, digest: preview.digest)
        let after = try await session.acceptSuggestion(id: suggestion.id, expected: base, wordsDigest: digest)
        #expect(after.version == before.version + 1)
        #expect(TimelineMap(cuts: after.project.cuts).duration < 6)
        do {
            try await session.acceptSuggestion(id: suggestion.id, expected: base, wordsDigest: digest)
            Issue.record("Expected stale rejection")
        } catch { #expect(error == ProjectSession.staleEdit) }
        let undone = try await session.undo()
        #expect(undone.project.cuts == before.cuts)
    }

    @Test func insertedFootageIsNotASpokenPause() throws {
        let f = try SessionFixture()
        let p = try f.store.mutate(command: "inserted-footage") { p in
            p.sources.append(Source(id: "b", mediaId: "sha256:b", path: "media/b.mp4", role: .broll, duration: 2))
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "b", in: 0, out: 2),
                      Cut(id: "c3", source: "a", in: 3.5, out: 6)]
            return "insert"
        }
        let content = try SessionContent.load(project: p, projectDir: f.dir)
        #expect(!EditorSuggestions.candidates(content: content).contains { $0.kind == .pause })
    }

    /// A teaser of a phrase that comes again later: its words count as played in the teaser, and the later place looked silent.
    @Test func speechThatPlaysTwiceIsNotAPause() throws {
        let f = try SessionFixture()
        let p = try f.store.mutate(command: "teaser") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 3.45, out: 4.95), Cut(id: "c2", source: "a", in: 0, out: 6)]
            return "teaser"
        }
        let pauses = EditorSuggestions.list(try SessionContent.load(project: p, projectDir: f.dir)).filter { $0.kind == .pause }
        #expect(!pauses.contains { $0.end > 1.5 + 3.5 })
    }

    @Test func fillerAcceptanceRemovesOnlyThePreviewedOccurrence() async throws {
        let f = try SessionFixture()
        var words = SessionFixture.words
        words[2].text = "um"
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: words),
                                  to: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        try f.store.mutate(command: "repeat") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 3), Cut(id: "c2", source: "a", in: 0, out: 3)]
            return "repeat"
        }
        let preview = try EditorSuggestions.preview(projectDir: f.dir)
        let item = try #require(preview.suggestions.first { $0.kind == .filler })
        let session = try await ProjectSession.open(f.dir, watch: false)
        let result = try await session.acceptSuggestion(id: item.id,
            expected: EditBase(version: preview.version, digest: preview.digest), wordsDigest: try #require(preview.wordsDigest))
        #expect(abs(TimelineMap(cuts: result.project.cuts).duration - (6 - (item.end - item.start))) < 0.001)
        #expect(result.project.cuts.contains { $0.source == "a" && $0.in == 0 && $0.out == 3 })
    }

}
