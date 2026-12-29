import Foundation
import Testing
@testable import EditDayCore

@Suite struct SpeechLanguageTests {
    @Test func codesAndNamesAreUnderstood() {
        let cases = ["fi": "fi", "Finnish": "fi", " FI ": "fi", "en_US": "en", "en-GB": "en", "pt_BR": "pt-BR", "pt": "pt", "zh": "zh", "zh-CN": "zh",
                     "zh_TW": "zh-Hant", "zh-Hant": "zh-Hant", "zh-Hant-HK": "zh-Hant", "nb": "no", "nb_NO": "no-NO", "iw": "he", "auto": "auto", "detect": "auto",
                     "chinese": "zh", "Japanese": "ja", "cantonese": "yue", "German": "de"]
        for (text, code) in cases { #expect(SpeechLanguage(text)?.code == code, "\(text)") }
        for text in ["", "klingon", "xx", "-", "e"] { #expect(SpeechLanguage(text) == nil, "\(text)") }
    }

    @Test func englishIsTheAbsenceOfAChoice() {
        #expect(SpeechLanguage(stored: nil) == .english && SpeechLanguage.english.stored == nil)
        #expect(SpeechLanguage(stored: "en_US").isEnglish)
        // A file from a newer version must not stop anything.
        #expect(SpeechLanguage(stored: "tlh").isEnglish)
        #expect(SpeechLanguage("fi")?.stored == "fi" && SpeechLanguage.auto.stored == "auto")
        #expect(WordTranscript(engine: "whisper", words: []).spoken.isEnglish)
        #expect(WordTranscript(engine: "apple", language: "fi_FI", words: []).spoken.base == "fi")
    }

    @Test func scripts() {
        func language(_ code: String) -> SpeechLanguage { SpeechLanguage(stored: code) }
        #expect(["ja", "zh", "zh-Hant", "th", "yue"].allSatisfy { !language($0).writesSpaces })
        #expect(["fi", "ko", "ar", "de", "en"].allSatisfy { language($0).writesSpaces })
        #expect(["ar", "he", "fa", "ur"].allSatisfy { language($0).isRightToLeft } && !language("fi").isRightToLeft)
        #expect(language("tr").lowercased("ILIK İyi") == "ılık iyi")
        #expect(language("fi").lowercased("ÄITI") == "äiti")
    }

    @Test func theListHasEveryLanguageOnceWithEnglishFirst() {
        let all = SpeechLanguage.all
        #expect(all.first == .english && !all.contains(.auto))
        #expect(all.count == 101 && Set(all.map(\.code)).count == 101)
        #expect(all.contains { $0.name == "Finnish" } && all.contains { $0.name == "Chinese (Traditional)" })
        // Every one is a name, not a code.
        #expect(all.filter { $0.name == $0.code }.map(\.code) == [])
        #expect(all.allSatisfy { SpeechLanguage($0.code) == $0 })
    }

    @Test func aProjectKeepsItsLanguageAndOldOnesStayAsTheyWere() throws {
        let old = try #require(String(data: ProjectCoding.encodeCanonical(Project.new(id: "a", title: "A")), encoding: .utf8))
        #expect(!old.contains("language"))
        var project = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
        #expect(project.language == nil && project.extras.isEmpty)
        #expect(String(data: try ProjectCoding.encodeCanonical(project), encoding: .utf8) == old)
        project.language = "fi"
        #expect(try JSONDecoder().decode(Project.self, from: ProjectCoding.encodeCanonical(project)) == project)

        var config = Config()
        #expect(String(data: try ProjectCoding.encodeCanonical(config), encoding: .utf8)?.contains("speechLanguage") == false)
        config.speechLanguage = "auto"
        #expect(try JSONDecoder().decode(Config.self, from: ProjectCoding.encodeCanonical(config)) == config)
    }

    @Test func correctionsWaitForTheirLanguage() {
        func transcript(_ language: String?, _ words: String...) -> WordTranscript {
            WordTranscript(engine: "whisper", language: language, words: words.enumerated().map { Word(text: $1, start: Double($0), end: Double($0) + 0.5) })
        }
        let english = transcript("en", "teh", "cat"), finnish = transcript("fi", "se", "kissa")
        let made = ManualCorrections.upsert([], word: 0, text: "the", in: english)
        #expect(ManualCorrections.kept(made, from: english, for: english) == made)
        #expect(ManualCorrections.kept(made, from: transcript(nil, "teh"), for: english) == made)

        let kept = ManualCorrections.kept(made, from: english, for: finnish)
        let heard = ManualCorrections.apply(kept, to: finnish, previousEngine: "whisper")
        #expect(heard.transcript == finnish && heard.applied == 0 && heard.corrections == kept)
        // One made on the Finnish words is its own.
        let both = ManualCorrections.upsert(kept, word: 0, text: "Se", in: finnish)
        #expect(both.count == 2)
        #expect(ManualCorrections.reconcile(finnish, applied: [], corrections: both).transcript.words.map(\.text) == ["Se", "kissa"])
        // Back in English the first is there again.
        let back = ManualCorrections.apply(ManualCorrections.kept(both, from: finnish, for: english), to: english, previousEngine: "whisper")
        #expect(back.transcript.words.map(\.text) == ["the", "cat"])
    }
}

@Suite struct TextPiecesTests {
    @Test func spacesSplitWhereThereAreSpaces() {
        for text in ["Hello there, world.", "ei vielä – kokeillaan", " two  spaces ", "¿Qué es esto?", "مرحبا بك في الفيديو", "안녕하세요 여러분", "it's one-way 3.4"] {
            #expect(TextPieces.split(text) == text.split(whereSeparator: \.isWhitespace).map(String.init), "\(text)")
        }
        #expect(TextPieces.split("") == [] && TextPieces.split("  ") == [])
    }

    @Test func wordsAreFoundInTextWithoutSpaces() {
        let japanese = "今日は小さな飛行機を作ります。「すごい！」"
        let pieces = TextPieces.split(japanese)
        #expect(pieces.count >= 6 && pieces.joined() == japanese)
        #expect(pieces.contains("作り") || pieces.contains("作ります。"))
        #expect(!pieces.dropFirst().contains { "。！」、".contains($0.first ?? " ") })
        #expect(!pieces.contains { $0.last == "「" })
        let thai = TextPieces.split("วันนี้เราจะสร้างเครื่องบิน")
        #expect(thai.count >= 4 && thai.joined() == "วันนี้เราจะสร้างเครื่องบิน")
        #expect(TextPieces.split("新しいiPhoneを 使う").joined() == "新しいiPhoneを使う")
    }

    @Test func wordsGoTogetherAsTheirScriptWritesThem() {
        #expect(TextPieces.join(["a", "b", "", "c"]) == "a b c")
        #expect(TextPieces.join(["今日", "は", "iPhone", "を"]) == "今日はiPhoneを")
        #expect(TextPieces.join(["วันนี้", "เรา"]) == "วันนี้เรา")
        #expect(TextPieces.join(["ใช้", "iPhone", "ใหม่"]) == "ใช้ iPhone ใหม่")
        #expect(TextPieces.join(["안녕하세요", "여러분"]) == "안녕하세요 여러분")
        #expect(TextPieces.width("abc") == 3 && TextPieces.width("飛行機") == 6)
    }

    @Test func timesAreSharedOutByCharacter() {
        // A syllable of one word with the first of the next, as engines give them.
        let words = UnspacedWords.words(from: [.init(text: "今", start: 0, end: 0.2, confidence: 1), .init(text: "日は", start: 0.2, end: 0.6, confidence: 0.5),
                                               .init(text: "。", start: 0.6, end: 0.9), .init(text: "学校", start: 1, end: 1.6)])
        #expect(words.map(\.text) == ["今日", "は。", "学校"])
        #expect(words.map(\.start) == [0, 0.4, 1] && words.map(\.end) == [0.4, 0.6, 1.6])
        #expect(words[0].confidence == 0.75)
        #expect(UnspacedWords.words(from: []).isEmpty)
    }
}
