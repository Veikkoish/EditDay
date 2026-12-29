import Foundation
import Testing
@testable import EditDayCore

@Suite struct CaptionTranslationModelTests {
    @Test func oldCaptionsStayByteForByteAndNewOnesComeBack() throws {
        let old = Data(#"{"mode":"auto","overrides":[]}"#.utf8), encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var captions = try JSONDecoder().decode(Captions.self, from: old)
        #expect(captions.translations.isEmpty && captions.shown == nil)
        #expect(try encoder.encode(captions) == old)
        captions.translations = [Captions.Translation(language: "fi", cards: [
            .init(start: 1, end: 2, source: "a", original: "hi", text: "hei", extras: ["by": .string("agent")]), .init(caption: "m1", original: "", text: ""),
        ], extras: ["later": .bool(true)])]
        captions.translations[0].cards[1].afterStart = 1
        captions.translations[0].cards[1].afterSource = "a"
        captions.translations[0].cards[1].afterCaption = "m0"
        captions.shown = "fi"
        #expect(try JSONDecoder().decode(Captions.self, from: encoder.encode(captions)) == captions)
    }

    /// Two recordings joined on one timeline can say things at the same source time.
    @Test func aCardOfAnotherSourceIsAnotherCard() throws {
        var project = try Project.fixtureForTranslations()
        let words = [Word(text: "hello", start: 0, end: 1, source: "a"), Word(text: "hello", start: 0, end: 1, source: "b")]
        let cards = words.enumerated().map { CaptionCard(text: $1.text, start: $1.start, end: $1.end, firstWord: $0, lastWord: $0) }
        let transcript = WordTranscript(engine: "w", words: words)
        func built() -> TimelineBuilder.Detailed { TimelineBuilder.buildDetailed(project: project, words: transcript, captions: cards, style: .default) }
        let finnish = SpeechLanguage(stored: "fi")
        #expect(CaptionTranslations.set([0: "hei", 1: "moi"], language: finnish, project: &project, detailed: built(), words: words).isEmpty)
        project.captions.shown = "fi"
        #expect(built().timeline.shownCaptions.map(\.text) == ["hei", "moi"])
        #expect(CaptionTranslations.set([5: "x"], language: finnish, project: &project, detailed: built(), words: words) == [5])
    }
}

extension Project {
    fileprivate static func fixtureForTranslations() throws -> Project {
        var project = Project(id: "t", title: "T")
        project.sources = ["a", "b"].map { Source(id: $0, mediaId: "sha256:\($0)", path: "media/\($0).mp4", role: .talent, duration: 2) }
        project.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "b", in: 0, out: 2)]
        return project
    }
}
