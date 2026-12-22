import Foundation
import Testing
@testable import EditDayCore

@Suite struct CaptionSuppressionTests {
    private let words = ["one", "two", "three", "four"].enumerated().map { Word(text: $1, start: Double($0), end: Double($0) + 0.9) }

    private func shown(_ groups: [ClosedRange<Int>], hidden: [String], words: [Word]? = nil) -> [String] {
        let words = words ?? self.words
        var p = TimelineBuilderTests.project(cuts: [Cut(id: "a", source: "a", in: 0, out: 5)])
        p.captions.suppressed = hidden
        let cards = groups.map { card($0) }
        return TimelineBuilder.build(project: p, words: WordTranscript(engine: "t", source: "a", words: words),
                                     captions: cards, style: CaptionStyle()).captions.map(\.text)
    }

    private func card(_ range: ClosedRange<Int>) -> CaptionCard {
        CaptionCard(text: words[range].map(\.text).joined(separator: " "), start: words[range.lowerBound].start,
                    end: words[range.upperBound].end, firstWord: range.lowerBound, lastWord: range.upperBound)
    }

    @Test func aDeletedCaptionStaysDeletedWhenTheWordsAreGroupedAnew() {
        let deleted = card(1...2).originKey
        #expect(shown([0...0, 1...2, 3...3], hidden: [deleted]) == ["one", "four"])
        // Smaller and larger cards: only the deleted words are gone.
        #expect(shown([0...0, 1...1, 2...2, 3...3], hidden: [deleted]) == ["one", "four"])
        #expect(shown([0...1, 2...3], hidden: [deleted]) == ["one", "four"])
    }

    @Test func wordsFromSeveralRecordingsStayHiddenToo() {
        var mixed = words
        for i in mixed.indices { mixed[i].source = "a" }
        let deleted = card(1...2).originKey
        #expect(shown([0...0, 1...1, 2...3], hidden: [deleted], words: mixed) == ["one", "four"])
        // Another recording's words at those times are not the deleted ones.
        mixed[1].source = "b"
        #expect(TimelineBuilder.hiddenWords([1...2.9], words: mixed).isEmpty)
    }

    @Test func anExactCardHidesOnlyItself() {
        #expect(shown([0...1, 2...3], hidden: [card(0...1).originKey]) == ["three four"])
        #expect(shown([0...1, 2...3], hidden: ["nonsense", "1-2-3", ""]) == ["one two", "three four"])
    }
}
