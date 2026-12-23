import Foundation
import Testing
@testable import EditDayCore

@Suite struct CaptionGrouperTests {
    /// Words back to back (0.3 s each, 0.05 s gaps).
    static func words(_ text: String) -> [Word] {
        text.split(separator: " ").enumerated().map { i, w in
            Word(text: String(w), start: Double(i) * 0.35, end: Double(i) * 0.35 + 0.3)
        }
    }

    @Test func atMostThreeWords() {
        let cards = CaptionGrouper.group(Self.words("a b c d e f g"))
        #expect(cards.map(\.text) == ["a b c", "d e f", "g"])
        #expect(cards.map(\.firstWord) == [0, 3, 6])
        #expect(cards.map(\.lastWord) == [2, 5, 6])
    }

    @Test func splitsAtPause() {
        var w = Self.words("one two three")
        w[2].start = w[1].end + 0.25
        w[2].end = w[2].start + 0.3
        #expect(CaptionGrouper.group(w).map(\.text) == ["one two", "three"])
        w[2].start = w[1].end + 0.2  // not more than 0.2: same card
        #expect(CaptionGrouper.group(w).map(\.text) == ["one two three"])
    }

    @Test func splitsAfterSentencePunctuationAndStripsIt() {
        let cards = CaptionGrouper.group(Self.words("Here's why. Inside the SIM… is Ki? Yes! ok"))
        #expect(cards.map(\.text) == ["Here's why", "Inside the SIM", "is Ki", "Yes", "ok"])
    }

    @Test func keepsInnerCommas() {
        #expect(CaptionGrouper.group(Self.words("so, how does")).map(\.text) == ["so, how does"])
    }

    @Test func splitsPastFourteenChars() {
        // "network credentials" is 19 chars: each long word on its own card.
        let cards = CaptionGrouper.group(Self.words("the network credentials can't"))
        #expect(cards.map(\.text) == ["the network", "credentials", "can't"])
        // A single long word still forms its own card.
        #expect(CaptionGrouper.group(Self.words("authentication-everywhere")).map(\.text) == ["authentication-everywhere"])
        // Exactly 14 fits.
        #expect(CaptionGrouper.group(Self.words("abcd efgh ijkl")).map(\.text) == ["abcd efgh ijkl"])
    }

    @Test func closesSmallGapsOnly() {
        var w = Self.words("a b c d e f")
        // Card 1 ends at w[2].end; card 2 starts 0.05 s later -> closed.
        let cards = CaptionGrouper.group(w)
        #expect(cards[0].end == cards[1].start)
        // A 0.18 s gap (> 0.15, ≤ 0.2 so no pause split; forced by 3-word limit) stays open.
        w[3].start = w[2].end + 0.18
        let open = CaptionGrouper.group(w)
        #expect(open[0].end == w[2].end)
        #expect(open[1].start == w[3].start)
    }

    @Test func lowercaseOption() {
        let w = Self.words("Inside the SIM")
        #expect(CaptionGrouper.group(w).first?.text == "Inside the SIM")
        #expect(CaptionGrouper.group(w, options: CaptionOptions(lowercase: true)).first?.text == "inside the sim")
    }

    @Test func timesAndEmpty() {
        let w = Self.words("a b")
        let cards = CaptionGrouper.group(w)
        #expect(cards == [CaptionCard(text: "a b", start: 0, end: w[1].end, firstWord: 0, lastWord: 1)])
        #expect(CaptionGrouper.group([]).isEmpty)
    }

    /// A lone "&" at the start of a card was left out of the video.
    @Test func spokenSymbolsAreWords() {
        let words = Self.words("this is research & development + 5 % 👍"), cuts = [Cut(id: "c", source: "a", in: 0, out: 10)]
        let cards = CaptionGrouper.group(words)
        #expect(cards.map(\.text) == ["this is", "research &", "development +", "5 % 👍"])
        let shown = TimelineBuilder.mapCards(cards, words: words, map: TimelineMap(cuts: cuts), sourceId: "a", lowercase: false)
        #expect(shown.map(\.caption.text) == cards.map(\.text))
        #expect(CaptionGrouper.group(Self.words("& then")).map(\.text) == ["& then"])
    }

    @Test func punctuationOnlyWordsAttachToPreviousCard() {
        var w = Self.words("so - the sim … is -")
        let cards = CaptionGrouper.group(w)
        #expect(cards.map(\.text) == ["so the sim", "is"])
        #expect(!cards.contains { $0.text.isEmpty || $0.text == "-" || $0.text != $0.text.trimmingCharacters(in: .whitespaces) })
        #expect(cards.map(\.firstWord) == [0, 5])
        #expect(cards.map(\.lastWord) == [3, 5])
        // "…" closes the first card and extends its end; the trailing "-" extends the last card.
        #expect(cards[0].end >= w[4].end && cards[0].end <= cards[1].start)
        #expect(cards[1].end == w[6].end)
        // Leading punctuation never starts a card.
        w = Self.words("- … hello")
        #expect(CaptionGrouper.group(w).map(\.text) == ["hello"])
        #expect(CaptionGrouper.group(w).first?.firstWord == 2)
    }
}
