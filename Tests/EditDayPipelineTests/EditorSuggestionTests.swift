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

    @Test func bounded() {
        let words = (0..<80).map { word($0, "um", Double($0), Double($0) + 0.1) }
        #expect(EditorSuggestions.candidates(words: words).count == 30)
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
