import Foundation
import Testing
@testable import EditDayCore

private func language(_ code: String) -> SpeechLanguage { SpeechLanguage(stored: code) }

/// "a b | c": words of 0.3 s, a bar is a pause of 0.8 s.
private func said(_ text: String) -> [Word] {
    var t = 0.0
    return text.split(separator: " ").compactMap { part in
        if part == "|" { t += 0.8; return nil }
        defer { t += 0.32 }
        return Word(text: String(part), start: t, end: t + 0.3)
    }
}

@Suite struct LanguageRulesTests {
    private func retakes(_ text: String, _ code: String) -> Int {
        let words = said(text)
        return Roughcut.plan(words: words, silences: nil, sourceId: "a", sourceDuration: (words.last?.end ?? 0) + 1,
                             options: RoughcutOptions(language: language(code))).retakes.count
    }

    @Test func aFillerIsASoundInItsOwnLanguage() {
        #expect(language("en").fillers == ["um", "uh", "erm", "hmm"])
        #expect(!language("de").fillers.contains("um") && !language("de").fillers.contains("er") && language("de").fillers.contains("ähm"))
        #expect(!language("pt").fillers.contains("um") && !language("et").fillers.contains("öö") && language("fi").fillers.contains("öö"))
        #expect(language("ja").fillers.isEmpty && language("sw").fillers.isEmpty && language("auto").fillers.isEmpty)
        // As the words are compared.
        for code in SpeechLanguage.whisper {
            #expect(language(code).fillers.allSatisfy { TextNormalizer.normalize($0) == $0 }, "\(code)")
        }
    }

    /// The same words over again are a retake in any language with words; meaning is only read in English.
    @Test func repeatsCountAndEnglishMeaningsDoNot() {
        #expect(retakes("Tämä käämi on niin, | Tämä käämi on niin pieni että se mahtuu taskuun.", "fi") == 1)
        #expect(retakes("Tämä on ensimmäinen käämi. | Se toimii hyvin.", "fi") == 0)
        #expect(retakes("Dieser Motor ist | Dieser Motor ist viel stärker als der alte.", "de") == 1)
        // "Do that again" announces a retake in English and nothing in a language where it is not said.
        let announced = "We made a small motor here. | Let me do that again. | We made a small motor here."
        #expect(retakes(announced, "en") == 1 && retakes(announced, "fi") == 0)
        // "The" at the end leaves an English sentence hanging.
        let hanging = "I opened back of the. | I opened back of the phone today."
        #expect(retakes(hanging, "en") == 1)
    }

    @Test func withoutSpacesNothingIsTakenForARetake() {
        let words = "今日 は 飛行 機 を 作り ます。 | 今日 は 飛行 機 を 飛ばし ます。"
        #expect(retakes(words, "ja") == 0)
        // Pauses are still shortened.
        let plan = Roughcut.plan(words: said("今日 は | | 飛行"), silences: nil, sourceId: "a", sourceDuration: 4, options: RoughcutOptions(language: language("ja")))
        #expect(plan.removed.contains { $0.reason == .silence })
    }

    @Test func sentencesEndInEveryScript() {
        for text in ["作ります。", "すごい！", "何？", "ما هذا؟", "یہ ہے۔", "है।", "「すごい！」", "end."] { #expect(RetakeDetector.endsSentence(text), "\(text)") }
        for text in ["作ります、", "لأن،", "so,", "wait..", "Hmm"] { #expect(!RetakeDetector.endsSentence(text), "\(text)") }
    }

    /// An invented sentence is dropped on its own only if the one before it is seen to end.
    @Test func inventedSentencesAreFoundInAnyScript() {
        let words = [Word(text: "作り", start: 0, end: 0.5), Word(text: "ます。", start: 0.5, end: 1), Word(text: "ご", start: 1.6, end: 2.2), Word(text: "視聴。", start: 2.2, end: 3)]
        #expect(InventedSpeech.removing(from: words, silences: [1.05...5], duration: 5).map(\.text) == ["作り", "ます。"])
    }

    @Test func scriptTermsFollowTheLanguage() {
        let german = "Heute zeige ich den Motor von Siemens. Der eSIM Chip ist klein."
        #expect(ScriptParser.parse(german, language: language("de")).terms == ["eSIM"])
        #expect(ScriptParser.parse(german).terms.contains("Motor"))
        #expect(ScriptParser.parse("Kortti on SIM:n sisällä ja Nokia teki sen.", language: language("fi")).terms == ["SIM", "Nokia"])
        // Nobody knows yet what is spoken.
        #expect(ScriptParser.parse(german, language: .auto).terms == ["eSIM"])
    }

    @Test func spellingIsCorrectedWithoutEnglishSounds() {
        func corrected(_ text: String, _ script: String, _ code: String, terms: [String] = []) -> String {
            let words = TextPieces.split(text).enumerated().map { Word(text: $1, start: Double($0), end: Double($0) + 0.5) }
            let result = TranscriptCorrector.correct(WordTranscript(engine: "w", language: code, words: words), script: ScriptParser.parse(script, language: language(code)),
                                                     vocabulary: Vocabulary(terms: terms))
            return TextPieces.join(result.transcript.words.map(\.text))
        }
        #expect(corrected("tänään rakennan pienen lentokonen pöydälle", "Tänään rakennan pienen lentokoneen pöydälle.", "fi") == "tänään rakennan pienen lentokoneen pöydälle")
        // "Kai" sounds like "Ki" to an English ear. In Finnish it is a word.
        #expect(corrected("avain on kai kortilla nyt", "Avain on Ki kortilla nyt.", "fi", terms: ["Ki"]) == "avain on kai kortilla nyt")
        #expect(corrected("今日は新しいiphoneを使います", "今日は新しいiPhoneを使います。", "ja", terms: ["iPhone"]).contains("iPhone"))
    }

    @Test func aScriptWithoutSpacesIsFoundAgain() {
        let script = ScriptParser.parse("今日は小さな飛行機を作ります。最初の飛行は失敗しました。翼が軽すぎたからです。", language: language("ja"))
        let other = ScriptParser.parse("新しい電話の中を見てみましょう。電池はとても大きいです。", language: language("ja"))
        let heard = TextNormalizer.tokens("今日は小さな飛行機を作ります。最初の飛行は失敗しました。")
        #expect(ScriptMatcher.score(transcript: heard, script: script) > 0.35)
        #expect(ScriptMatcher.score(transcript: heard, script: other) < 0.35)
    }
}

@Suite struct CaptionLanguageTests {
    private func cards(_ text: String, _ code: String, chars: Int = 16, words: Int = 3, lowercase: Bool = false) -> [String] {
        var t = 0.0
        let said = TextPieces.split(text).map { piece in
            defer { t += 0.3 }
            return Word(text: piece, start: t, end: t + 0.3)
        }
        return CaptionGrouper.group(said, options: CaptionOptions(maxWords: words, maxChars: chars, lowercase: lowercase, language: language(code))).map(\.text)
    }

    @Test func roomDecidesWhereThereAreNoSpaces() {
        let text = "今日は小さな飛行機を作ります。最初の飛行は失敗しました。"
        let cards = cards(text, "ja")
        #expect(cards.joined() == text.filter { $0 != "。" })
        #expect(cards.allSatisfy { TextPieces.width($0) <= 18 } && cards.count <= 6)
        // None begins with a piece that belongs to the card before it.
        #expect(!cards.contains { TextPieces.clings(TextPieces.split($0).first ?? "") })
        // One word at a time stays one at a time.
        #expect(self.cards("今日は学校", "ja", words: 1).count >= 3)
        let thai = self.cards("วันนี้ฉันสร้างเครื่องบินลำเล็ก", "th")
        #expect(thai.joined() == "วันนี้ฉันสร้างเครื่องบินลำเล็ก" && thai.allSatisfy { $0.count <= 16 })
    }

    @Test func spacedLanguagesGroupLikeEnglish() {
        #expect(cards("¿Por qué falló el primer vuelo? ¡Vamos!", "es") == ["Por qué falló", "el primer vuelo", "Vamos"])
        #expect(cards("ما هذا؟ هذه طائرة.", "ar") == ["ما هذا", "هذه طائرة"])
        #expect(cards("Donaudampfschifffahrtsgesellschaft ist lang", "de") == ["Donaudampfschifffahrtsgesellschaft", "ist lang"])
        #expect(cards("IŞIK İyi", "tr", lowercase: true) == ["ışık iyi"])
        #expect(TimelineBuilder.cardText(["¿Qué", "es?"], lowercase: true) == "qué es")
        #expect(TimelineBuilder.cardText(["IŞIK"], lowercase: true, language: language("tr")) == "ışık")
    }

    @Test func wordsLightUpWhenTheyAreSaid() {
        // Heard as 飛行|機, shown with its particle: 飛行, 機を, 作ります.
        let tokens: [RenderTimeline.Caption.Token] = ["飛行", "機", "を", "作り", "ます"].enumerated().map { .init(text: $1, start: Double($0) * 0.5, keyword: $0 == 3 ? true : nil, word: $0) }
        let words = CaptionWords.timed("飛行機を作ります", start: 0, end: 2.5, tokens: tokens)
        #expect(words.map(\.text).joined() == "飛行機を作ります" && words.last?.text == "作ります")
        #expect(words.last?.start == 1.5 && words.last?.isKeyword == true && words.first?.isKeyword == false)
        #expect(zip(words, words.dropFirst()).allSatisfy { $0.start < $1.start && $0.pieces.upperBound == $1.pieces.lowerBound })
        // Another text typed over it shares the time as in any language.
        let typed = CaptionWords.timed("新しい学校へ行く", start: 0, end: 2, tokens: tokens)
        #expect(typed.first?.start == 0 && typed.count > 1 && zip(typed, typed.dropFirst()).allSatisfy { $0.start < $1.start })
    }

    @Test func subtitlesBreakBetweenWords() throws {
        let words = TextPieces.split("今日は小さな飛行機を作ります最初の飛行は失敗しました翼が軽すぎたからですもう一度やってみます")
        let captions = words.enumerated().map { RenderTimeline.Caption(text: $1, start: Double($0) * 0.2, end: Double($0 + 1) * 0.2) }
        let lines = Subtitles.lines(captions)
        #expect(lines.map(\.text).joined() == words.joined())
        for line in lines { for row in Subtitles.wrapped(line.text).split(separator: "\n") { #expect(TextPieces.width(row) <= Subtitles.wideLineLength, "\(row)") } }
        let arabic = Subtitles.lines([.init(text: "ما هذا؟", start: 0, end: 1), .init(text: "طائرة", start: 1, end: 2)])
        #expect(arabic.count == 2)
    }
}
