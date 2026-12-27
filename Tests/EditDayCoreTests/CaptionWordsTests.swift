import Foundation
import Testing
@testable import EditDayCore

typealias Token = RenderTimeline.Caption.Token

/// Which word is being said, and what is drawn for it.
@Suite struct CaptionWordsTests {
    private func timed(_ text: String, _ tokens: [(String, Double)], start: Double = 10, end: Double = 12) -> [CaptionWord] {
        CaptionWords.timed(text, start: start, end: end, tokens: tokens.map { Token(text: $0.0, start: $0.1) })
    }

    private func starts(_ words: [CaptionWord]) -> [Double] { words.map { ($0.start * 100).rounded() / 100 } }

    @Test func heardWordsKeepTheirTimesAndPunctuationBelongsToTheWordBefore() {
        let words = timed("Well, that – works", [("Well,", 10), ("that", 10.4), ("–", 10.8), ("works.", 11)])
        #expect(words.map(\.text) == ["Well,", "that –", "works"])
        #expect(words.map(\.pieces) == [0..<1, 1..<3, 3..<4])
        #expect(starts(words) == [10, 10.4, 11])
        // Before the first word, and alone.
        #expect(timed("– yes", []).map(\.pieces) == [0..<2])
        #expect(timed("…", []).map(\.pieces) == [0..<1])
        #expect(timed("  ", []).isEmpty)
        // A line break is a space like any other.
        #expect(timed("big\nbattery", [("big", 10), ("battery", 11)]).map(\.pieces) == [0..<1, 1..<2])
    }

    @Test func correctedMergedAndSplitWordsKeepAUsefulTime() {
        // One word for another: same place, same time.
        #expect(starts(timed("called Key", [("called", 10), ("Ki", 10.7)])) == [10, 10.7])
        // One heard word that became two shares its time by length.
        #expect(starts(timed("in New York", [("in", 10), ("New York", 11)])) == [10, 11, 11.43])
        // Two that became one take the time of the first.
        #expect(starts(timed("a notebook here", [("a", 10), ("note", 10.5), ("book", 11), ("here", 11.5)])) == [10, 10.5, 11.5])
        // A word put in shares the time of the ones around it, and the rest stays.
        #expect(starts(timed("the very big one", [("the", 10), ("big", 10.6), ("one", 11.5)])) == [10, 10.26, 10.6, 11.5])
        #expect(starts(timed("so hello", [("hello", 10)])) == [10, 10.57])
        // Nothing is known: by length.
        #expect(starts(timed("a longer", [])) == [10, 10.29])
        #expect(starts(timed("completely other text", [("no", 10)])) == [10, 11.05, 11.58])
    }

    @Test func aTrimmedCaptionStillShowsEveryWord() {
        let heard = [("one", 10.0), ("two", 10.5), ("three", 11.0), ("four", 11.5)]
        // Later start: what was said before is there at once. Earlier end: the words after it squeeze in.
        #expect(starts(timed("one two three four", heard, start: 10.8)) == [10.8, 10.8, 11, 11.5])
        let short = timed("one two three four", heard, end: 11.2)
        #expect(starts(short) == [10, 10.5, 11, 11.11] && short.allSatisfy { $0.start < 11.2 })
        // Earlier start: the first word begins with the caption.
        #expect(starts(timed("one two three four", heard, start: 9)) == [9, 10.5, 11, 11.5])
        // Crammed words never go backwards.
        let crammed = timed("one two three four", [("one", 10), ("two", 10), ("three", 10), ("four", 10.001)])
        #expect(zip(crammed, crammed.dropFirst()).allSatisfy { $0.start < $1.start })
    }

    /// Whatever is typed over whatever was heard: every piece once, times inside the caption and in order.
    @Test func anyTextGivesOrderedWords() {
        var random = TimelineEditPropertyTests.Seeded(state: 11)
        let all = ["the", "big", "–", "…", "battery,", "New York", "🙂", "a", "Ki.", "5 %"]
        func some() -> [String] { (0..<Int.random(in: 0...7, using: &random)).map { _ in all.randomElement(using: &random) ?? "" } }
        for _ in 0..<2000 {
            var at = 9.5
            let heard = some().map { text -> (String, Double) in at += Double.random(in: 0...0.6, using: &random); return (text, at) }
            let text = some().joined(separator: Bool.random(using: &random) ? " " : "\n")
            let words = timed(text, heard), pieces = text.split(whereSeparator: \.isWhitespace).count
            #expect(words.flatMap { Array($0.pieces) } == Array(0..<pieces), "\(text)")
            #expect(words.first?.start ?? 10 == 10 && words.allSatisfy { $0.start >= 10 && $0.start < 12 })
            #expect(zip(words, words.dropFirst()).allSatisfy { $0.start <= $1.start })
        }
    }

    // MARK: - Through the timeline

    static let words = WordTranscript(engine: "t", source: "a", words: [
        Word(text: "the", start: 1, end: 1.2), Word(text: "big", start: 1.3, end: 1.6), Word(text: "one,", start: 1.7, end: 2),
        Word(text: "it", start: 4, end: 4.2), Word(text: "works", start: 4.4, end: 5),
    ])

    static func build(_ cuts: [Cut] = [Cut(id: "c1", source: "a", in: 0, out: 6)], style: CaptionStyle = .default, words: WordTranscript = words,
                      _ change: (inout Project) -> Void = { _ in }) -> TimelineBuilder.Detailed {
        var p = TimelineBuilderTests.project(cuts: cuts)
        change(&p)
        return TimelineBuilder.buildDetailed(project: p, words: words, captions: nil, style: style)
    }

    @Test func timesFollowCutsAndSpeed() {
        var fast = Cut(id: "c2", source: "a", in: 3, out: 6)
        fast.speed = 2
        let cut = Self.build([Cut(id: "c1", source: "a", in: 1.25, out: 2), fast]).timeline.captions
        #expect(cut.map(\.text) == ["big one", "it", "works"])
        #expect(starts(CaptionWords.timed(cut[0])) == [0.05, 0.45])
        #expect(cut[1].start == 1.25 && abs(cut[2].start - 1.45) < 0.001)
        // Without a pause between them both are in one caption.
        let near = WordTranscript(engine: "t", source: "a", words: [Word(text: "it", start: 4, end: 4.3), Word(text: "works", start: 4.4, end: 5)])
        let one = Self.build([fast], words: near).timeline.captions
        #expect(one.count == 1 && starts(CaptionWords.timed(one[0])) == [0.5, 0.7])
    }

    @Test func typedTextTakesTheTimesOfTheWordsItStandsFor() throws {
        let d = Self.build { $0.captions.overrides = [.init(card: 0, text: "the very big one!")] }
        let caption = try #require(d.timeline.captions.first)
        #expect(caption.text == "the very big one!" && starts(CaptionWords.timed(caption)) == [1, 1.13, 1.3, 1.7])
        // Manual ones too, also after the text is typed again.
        var captions = Captions()
        captions.manual = [caption]
        captions.manual[0].manual = true
        let isSet = captions.setManualText("the small one", id: caption.id)
        #expect(isSet)
        #expect(starts(CaptionWords.timed(captions.manual[0])) == [1, 1.13, 1.7])
    }

    // MARK: - What is drawn

    @Test func theHighlightHoldsUntilTheNextWord() throws {
        let words = timed("one two", [("one", 10), ("two", 11)])
        let look = CaptionLook(highlight: .color)
        func spoken(_ t: Double) -> [Int?] { CaptionMoment.parts(words, start: 10, look: look, at: t).map(\.part.spoken) }
        #expect(spoken(10) == [0] && spoken(10.99) == [0] && spoken(11) == [1] && spoken(11.99) == [1])
        // Rounding must not leave the first frame without a word.
        #expect(spoken(9.9999) == [0])
        // Only keywords: one picture that never changes.
        let still = [10, 10.05, 11.5].map { CaptionMoment.parts(words, start: 10, look: nil, at: $0) }
        #expect(still.allSatisfy { $0.count == 1 && $0[0].part == CaptionPart(words: 0..<2) && $0[0].scale == 1 })
    }

    @Test func popsGrowToFullSizeAndNeverPast() throws {
        let words = timed("one two three", [("one", 10), ("two", 11), ("three", 11.05)])
        let card = CaptionLook(pop: .card), word = CaptionLook(highlight: .box, pop: .word)
        #expect(CaptionMoment.parts(words, start: 10, look: card, at: 10)[0].scale == CaptionMoment.smallest)
        #expect(CaptionMoment.parts(words, start: 10, look: card, at: 10.15)[0].scale == 1)
        let coming = CaptionMoment.parts(words, start: 10, look: word, at: 11.01)
        #expect(coming.map(\.part) == [CaptionPart(words: 0..<1), CaptionPart(words: 1..<2, spoken: 1, isCard: false)])
        #expect(coming[0].scale == 1 && coming[1].scale < 1)
        // "two" is there before "three" comes, though that is sooner than a pop takes.
        #expect(CaptionMoment.parts(words, start: 10, look: word, at: 11.0499)[1].scale > 0.999)
        #expect(CaptionMoment.parts(words, start: 10, look: word, at: 11.9).map(\.part) == [CaptionPart(words: 0..<3, spoken: 2)])
        for t in stride(from: 10, to: 12, by: 0.01) {
            for look in [card, word] {
                let scales = CaptionMoment.parts(words, start: 10, look: look, at: t).map(\.scale)
                #expect(scales.allSatisfy { $0 >= CaptionMoment.smallest && $0 <= 1 })
            }
        }
    }

    @Test func aStillStyleAsksForNoWords() throws {
        #expect(CaptionLook(.default) == nil)
        var style = CaptionStyle.default
        (style.highlight, style.pop) = (.unknown("glow"), .unknown("spin"))
        #expect(CaptionLook(style) == nil)
        let still = Self.build(style: style).timeline
        #expect(still.captionLook == nil && still.captions.allSatisfy { still.animatedWords(of: $0) == nil })
        style.pop = .card
        let moving = Self.build(style: style).timeline
        #expect(moving.captions.allSatisfy { moving.animatedWords(of: $0)?.isEmpty == false })
        // It is the same timeline for everything else: subtitles do not change.
        #expect(moving.captions == still.captions && Subtitles.srt(moving.captions) == Subtitles.srt(still.captions))
        let kept = try JSONDecoder().decode(RenderTimeline.self, from: JSONEncoder().encode(moving))
        #expect(kept.captionLook == CaptionLook(highlight: .unknown("glow"), pop: .card))
    }

    // MARK: - Saved

    @Test func oldAndNewerProjectsRoundTrip() throws {
        let old = try JSONDecoder().decode(Captions.self, from: Data(##"{"mode":"auto","overrides":[],"color":"#FFFFFF"}"##.utf8))
        #expect(old.highlight == nil && old.pop == nil && old.keywords.isEmpty)
        let text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(["highlight", "pop", "keyword"].allSatisfy { !text.contains($0) })
        let newer = Data("""
        {"mode":"auto","overrides":[],"highlight":"glow","highlightColor":"#00FF00","pop":"spin","keywordColor":"#112233",
         "keywords":[{"start":1.5,"text":"Ki","source":"b","weight":2}],
         "manual":[{"text":"hi you","start":0,"end":1,"tokens":[{"text":"hi","start":0,"keyword":true},{"text":"you","start":0.5}]}]}
        """.utf8)
        let captions = try JSONDecoder().decode(Captions.self, from: newer)
        #expect(captions.highlight == .unknown("glow") && captions.pop == .unknown("spin"))
        #expect(captions.keywords == [.init(start: 1.5, text: "Ki", source: "b", extras: ["weight": .number(2)])])
        let a = try JSONDecoder().decode(JSONValue.self, from: newer)
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(captions)) == a)
        // A look saved for new projects before these settings existed.
        let saved = Data(##"""
        {"preset":"outline","style":{"font":"Impact","weight":"bold","color":"#FFE600","outlineColor":"#000000","outlineWidth":0.16,
         "size":0.046,"centerY":0.7,"maxWidth":0.84,"box":false,"maxWords":3,"maxChars":16,"lowercase":false}}
        """##.utf8)
        var project = TimelineBuilderTests.project(cuts: [])
        try JSONDecoder().decode(CaptionDefault.self, from: saved).apply(to: &project)
        #expect(project.captions.color == "#FFE600" && project.captions.highlight == nil)
    }
}
