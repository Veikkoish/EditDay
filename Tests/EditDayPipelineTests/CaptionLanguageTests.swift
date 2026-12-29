import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// What follows a transcript goes by the language that was heard.
@Suite struct CaptionLanguagePipelineTests {
    private func fixture(_ language: String?, _ texts: [String], step: Double = 0.4) throws -> SessionFixture {
        let f = try SessionFixture()
        let words = texts.enumerated().map { Word(text: $1, start: Double($0) * step, end: Double($0 + 1) * step - 0.02) }
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", language: language, words: words), to: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        return f
    }

    @Test func subtitlesNameTheirLanguage() throws {
        let finnish = try fixture("fi", ["Hyvää", "päivää", "kaikille."]), english = try fixture("en_US", ["Hello", "there."])
        #expect(try SubtitleExport.run(projectDir: finnish.dir).file.hasSuffix(".fi.srt"))
        let vtt = try SubtitleExport.run(projectDir: finnish.dir, format: .vtt).file
        #expect(vtt.hasSuffix(".fi.vtt"))
        #expect(try String(contentsOf: finnish.dir.appendingPathComponent(vtt), encoding: .utf8).contains("Language: fi"))
        let plain = try SubtitleExport.run(projectDir: english.dir).file
        #expect(plain.hasSuffix("-v\(try english.store.load().version).srt"))
        // The ending of a file the user names decides what is in it.
        let named = finnish.dir.appendingPathComponent("renders/x.vtt")
        _ = try SubtitleExport.run(projectDir: finnish.dir, out: named)
        #expect(try String(contentsOf: named, encoding: .utf8).hasPrefix("WEBVTT"))
    }

    @Test func theLookKnowsTheLanguageAndEnglishDoesNotMentionIt() throws {
        for (heard, drawn) in [("ja", "ja"), ("en", nil), (nil, nil)] as [(String?, String?)] {
            let f = try fixture(heard, ["Hello"])
            #expect(try RenderInputs.load(projectDir: f.dir).style.language == drawn)
        }
    }

    @Test func suggestionsNeverTakeAWordForAFiller() throws {
        func fillers(_ language: String?, _ texts: [String]) throws -> [String] {
            let f = try fixture(language, texts)
            let content = try SessionContent.load(project: f.store.load(), projectDir: f.dir)
            return EditorSuggestions.list(content).filter { $0.kind == .filler }.map(\.detail)
        }
        #expect(try fillers("de", ["Es", "geht", "um", "ähm", "Strom."]) == ["ähm"])
        #expect(try fillers("en", ["It", "is", "um,", "power."]) == ["um,"])
        #expect(try fillers("fi", ["Se", "on", "öö", "virta."]) == ["öö"])
        #expect(try fillers("ja", ["今日", "は"]).isEmpty)
    }

    @Test func theTranscriptIsReadAsItIsWritten() throws {
        let japanese = try fixture("ja", ["今日", "は", "作り", "ます。", "次", "です。"])
        #expect(try TranscriptView().run(projectDir: japanese.dir).sentences.map(\.text) == ["今日は作ります。", "次です。"])
        // Thai has no full stops: a pause ends a line.
        let thai = try fixture("th", ["วันนี้", "เรา"], step: 1.0)
        #expect(try TranscriptView().run(projectDir: thai.dir).sentences.count == 1)
        let words = [Word(text: "วันนี้", start: 0, end: 0.5), Word(text: "เรา", start: 1.2, end: 1.5)]
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", language: "th", words: words),
                                  to: thai.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        #expect(try TranscriptView().run(projectDir: thai.dir).sentences.map(\.text) == ["วันนี้", "เรา"])
    }

    /// Correcting a word inside a typed caption finds it without spaces around it.
    @Test func aCorrectionReachesATypedCaptionWithoutSpaces() async throws {
        let f = try fixture("ja", ["今日", "は", "学校"]), session = try await ProjectSession.open(f.dir, watch: false)
        let content = await session.content, card = try #require(content.inputs.detailed.cards.first)
        _ = try await session.setCaptionText(card: 0, text: "今日は学校", wordsDigest: content.wordsDigest, start: card.start, end: card.end)
        let base = await EditBase(session.snapshot)
        let saved = try await session.setWordText(2, text: "電車", wordsDigest: content.wordsDigest, expected: base)
        #expect(saved.project.captions.overrides.first?.text == "今日は電車")
    }
}
