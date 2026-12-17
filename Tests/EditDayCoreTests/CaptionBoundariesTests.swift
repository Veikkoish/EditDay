import Foundation
import Testing
@testable import EditDayCore

@Suite struct CaptionBoundariesTests {
    let words = (0..<9).map { Word(text: "w\($0)", start: Double($0), end: Double($0) + 0.8) }
    var cards: [CaptionCard] {
        [0, 3, 6].map { CaptionCard(text: "c\($0)", start: Double($0), end: Double($0) + 2.8, firstWord: $0, lastWord: $0 + 2) }
    }

    @Test func split() throws {
        let b = try #require(CaptionBoundaries.splitting(card: 1, beforeWord: 4, cards: cards, words: words, in: []))
        #expect(b == [.init(op: .split, at: 4)])
        let r = CaptionBoundaries.apply(b, to: cards, words: words)
        #expect(r.orphaned == 0)
        #expect(r.cards.map(\.firstWord) == [0, 3, 4, 6])
        #expect(r.cards[1].end == 3.8 && r.cards[2].start == 4 && r.cards[2].end == cards[1].end)
    }

    @Test func merge() throws {
        let b = try #require(CaptionBoundaries.merging(card: 0, cards: cards, words: words, in: []))
        let r = CaptionBoundaries.apply(b, to: cards, words: words)
        #expect(r.cards.count == 2 && r.cards[0].lastWord == 5 && r.cards[0].end == cards[1].end)
    }

    @Test func invalid() {
        #expect(CaptionBoundaries.splitting(card: 1, beforeWord: 3, cards: cards, words: words, in: []) == nil)
        #expect(CaptionBoundaries.splitting(card: 1, beforeWord: 7, cards: cards, words: words, in: []) == nil)
        #expect(CaptionBoundaries.splitting(card: 9, beforeWord: 4, cards: cards, words: words, in: []) == nil)
        #expect(CaptionBoundaries.merging(card: 2, cards: cards, words: words, in: []) == nil)
    }

    @Test func splitThenMergeCancels() throws {
        let b = try #require(CaptionBoundaries.splitting(card: 1, beforeWord: 4, cards: cards, words: words, in: []))
        let applied = CaptionBoundaries.apply(b, to: cards, words: words).cards
        #expect(CaptionBoundaries.merging(card: 1, cards: applied, words: words, in: b) == [])
    }

    @Test func mergeThenSplitCancels() throws {
        let b = try #require(CaptionBoundaries.merging(card: 0, cards: cards, words: words, in: []))
        let applied = CaptionBoundaries.apply(b, to: cards, words: words).cards
        #expect(CaptionBoundaries.splitting(card: 0, beforeWord: 3, cards: applied, words: words, in: b) == [])
    }

    @Test func orphanedAndTolerance() {
        let r = CaptionBoundaries.apply([.init(op: .split, at: 4.5), .init(op: .merge, at: 4), .init(op: .split, at: 4.04)],
                                        to: cards, words: words)
        #expect(r.orphaned == 2)
        #expect(r.cards.count == 4)
        // Already a card start: satisfied, not orphaned.
        #expect(CaptionBoundaries.apply([.init(op: .split, at: 3)], to: cards, words: words).orphaned == 0)
    }

    @Test func builderAppliesBoundariesBeforeOverrides() throws {
        var project = Project(id: "p", title: "p")
        project.cuts = [Cut(id: "c1", source: "s", in: 0, out: 9)]
        project.captions.boundaries = [.init(op: .split, at: 4)]
        project.captions.overrides = [.init(card: 2, text: "last", start: 6, end: 8.8),
                                      .init(card: 1, text: "stale", start: 3, end: 5.8)]
        let d = TimelineBuilder.buildDetailed(project: project, words: WordTranscript(engine: "t", source: "s", words: words),
                                              captions: cards, style: CaptionStyle())
        #expect(d.cards.count == 4)
        #expect(d.timeline.captions.contains { $0.text == "last" })
        #expect(!d.timeline.captions.contains { $0.text == "stale" })
    }

    @Test func codingKeepsExtrasAndOmitsEmpty() throws {
        let json = #"{"mode":"auto","overrides":[],"boundaries":[{"op":"merge","at":3.5,"by":"me"}]}"#
        let c = try JSONDecoder().decode(Captions.self, from: Data(json.utf8))
        #expect(c.boundaries == [.init(op: .merge, at: 3.5, extras: ["by": "me"])])
        #expect(try JSONDecoder().decode(Captions.self, from: JSONEncoder().encode(c)) == c)
        let empty = try #require(String(data: JSONEncoder().encode(Captions()), encoding: .utf8))
        #expect(!empty.contains("boundaries"))
    }
}
