import Foundation
import Testing
@testable import EditDayCore

@Suite struct TimelineMapTests {
    let cuts = [Cut(id: "c1", source: "a", in: 1, out: 3), Cut(id: "c2", source: "a", in: 5, out: 6),
                Cut(id: "c3", source: "b", in: 0, out: 2)]

    @Test func durationAndMapping() throws {
        let map = TimelineMap(cuts: cuts)
        #expect(abs(map.duration - 5) < 1e-9)
        #expect(map.outputTime(forSource: "a", time: 2) == 1)
        #expect(map.outputTime(forSource: "a", time: 5.5) == 2.5)
        #expect(map.outputTime(forSource: "a", time: 4) == nil)
        #expect(map.outputTime(forSource: "b", time: 1) == 4)
        let s = try #require(map.sourceTime(forOutput: 2.5))
        #expect(s.sourceId == "a" && s.time == 5.5)
        #expect(map.sourceTime(forOutput: 9) == nil)
    }

    /// The quick lookups must answer exactly as a look at every cut would, with repeats, touching cuts, gaps and speed.
    @Test func lookupsMatchAFullSearch() {
        var random = TimelineEditPropertyTests.Seeded(state: 7)
        for round in 0..<300 {
            var cursor = 0.0
            let ordered = round % 2 == 0
            let cuts = (0..<Int.random(in: 0...9, using: &random)).map { i -> Cut in
                let from = ordered ? cursor + [0, 0, 0.5].randomElement(using: &random)! : Double(Int.random(in: 0...12, using: &random)) / 2
                cursor = from + Double(Int.random(in: 1...4, using: &random)) / 2
                var cut = Cut(id: "c\(i)", source: ["a", "b"].randomElement(using: &random)!, in: from, out: cursor)
                if Int.random(in: 0...3, using: &random) == 0 { cut.speed = 2 }
                if Int.random(in: 0...4, using: &random) == 0 { cut.outputStart = Double(i) * 2.5 }
                return cut
            }
            let map = TimelineMap(cuts: cuts), entries = map.entries
            for step in -2...60 {
                let time = Double(step) / 4
                for source in ["a", "b", "c"] {
                    #expect(map.entryIndex(forSource: source, time: time)
                        == entries.firstIndex { $0.sourceId == source && time >= $0.sourceIn && time <= $0.sourceOut })
                }
                let playing = entries.first { time + 1e-9 >= $0.outputStart && time + 1e-9 < $0.outputEnd }
                    ?? (abs(time - map.duration) < 1e-9 ? entries.last : nil)
                let found = map.sourceTime(forOutput: time)
                #expect(found?.sourceId == (time < 0 ? nil : playing?.sourceId))
                #expect(found?.time == (time < 0 ? nil : playing?.source(atOutput: time)))
            }
        }
    }

    @Test func roundTrips() throws {
        let map = TimelineMap(cuts: cuts)
        for t in stride(from: 0.0, through: 4.99, by: 0.13) {
            let s = try #require(map.sourceTime(forOutput: t))
            let back = try #require(map.outputTime(forSource: s.sourceId, time: s.time))
            #expect(abs(back - t) < 1e-9)
        }
    }

    @Test func repeatedRangeAndKeptRanges() {
        let map = TimelineMap(cuts: [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 1, out: 3),
                                     Cut(id: "c3", source: "a", in: 5, out: 6)])
        #expect(map.outputTime(forSource: "a", time: 1.5) == 1.5)  // first occurrence wins
        #expect(map.sourceTime(forOutput: 2.5)?.time == 1.5)
        #expect(map.keptRanges(for: "a") == [0...3, 5...6])
        #expect(map.keptRanges(for: "zz").isEmpty)
    }

    @Test func wordIndexMapping() {
        let words = [Word(text: "a", start: 1.0, end: 1.4), Word(text: "b", start: 3.5, end: 3.9),
                     Word(text: "c", start: 5.1, end: 5.5)]
        let map = TimelineMap(cuts: cuts)
        #expect(map.outputStart(ofWord: 0, in: words, sourceId: "a") == 0)
        #expect(map.outputStart(ofWord: 1, in: words, sourceId: "a") == nil)
        #expect(abs((map.outputStart(ofWord: 2, in: words, sourceId: "a") ?? -1) - 2.1) < 1e-9)
        #expect(map.wordIndex(atOutput: 2.2, in: words, sourceId: "a") == 2)
    }
}

@Suite struct TimelineBuilderTests {
    static func project(cuts: [Cut]) -> Project {
        var p = Project.new(id: "t", title: "t")
        p.format = Format(width: 1080, height: 1920, fps: 30)
        p.sources = [Source(id: "a", mediaId: "m", path: "raw/a.mov", duration: 10)]
        p.cuts = cuts
        return p
    }

    /// Words 0.4 s long with 0.1 s gaps starting at 0: word i at [0.5 i, 0.5 i + 0.4].
    static func words(_ n: Int) -> WordTranscript {
        WordTranscript(engine: "test", source: "a", words: (0..<n).map {
            Word(text: "w\($0)", start: Double($0) * 0.5, end: Double($0) * 0.5 + 0.4)
        })
    }

    @Test func noCutsUsesWholeSource() {
        let tl = TimelineBuilder.build(project: Self.project(cuts: []), words: nil, captions: nil, style: .default)
        #expect(tl.segments.count == 1)
        #expect(tl.segments[0].sourceOut == 10 && tl.segments[0].cropMode == "center")
        #expect(tl.width == 1080 && tl.height == 1920 && tl.fps == 30)
    }

    @Test func splitsCardSpanningRemovedGap() throws {
        // Keep [0, 1.45] and [2.45, 5]: word 3 (1.5–1.9) and word 4 (2.0–2.4) are removed.
        let cuts = [Cut(id: "c1", source: "a", in: 0, out: 1.45, crop: Crop(mode: "auto-face")),
                    Cut(id: "c2", source: "a", in: 2.45, out: 5)]
        let card = CaptionCard(text: "w2 w3 w4 w5 w6.", start: 1.0, end: 3.4, firstWord: 2, lastWord: 6)
        let tl = TimelineBuilder.build(project: Self.project(cuts: cuts), words: Self.words(10),
                                       captions: [card], style: .default)
        #expect(tl.segments.map(\.cropMode) == ["auto-face", "center"])
        #expect(tl.captions.map(\.text) == ["w2", "w5 w6"])
        let first = try #require(tl.captions.first), second = try #require(tl.captions.last)
        #expect(abs(first.start - 1.0) < 1e-9)
        #expect(abs(first.end - 1.5) < 1e-9)          // 0.1 s gap to the next card is closed
        #expect(abs(second.start - (1.45 + 0.05)) < 1e-9)  // word 5 at 2.5 → 1.45 + 0.05
        #expect(abs(second.end - (1.45 + 0.95)) < 1e-9)    // word 6 ends 3.4
    }

    @Test func keepsTinyCardsAndClampsToSegment() {
        // Only the tail of word 1's midpoint (0.7) survives: cut [0.65, 0.8] → card clamped to 0.15 s, still shown.
        let cuts = [Cut(id: "c1", source: "a", in: 0.65, out: 0.8), Cut(id: "c2", source: "a", in: 2.0, out: 3.0)]
        let tl = TimelineBuilder.build(project: Self.project(cuts: cuts), words: Self.words(10),
                                       captions: [CaptionCard(text: "w1", start: 0.5, end: 0.9, firstWord: 1, lastWord: 1),
                                                  CaptionCard(text: "w4 w5", start: 2.0, end: 2.9, firstWord: 4, lastWord: 5)],
                                       style: .default)
        #expect(tl.captions.map(\.text) == ["w1", "w4 w5"])
        #expect(abs((tl.captions.first?.end ?? -1) - 0.15) < 1e-9)
        #expect(abs((tl.captions.last?.start ?? -1) - 0.15) < 1e-9)
    }

    @Test func groupsWordsWhenNoCaptionsAndLowercases() {
        var style = CaptionStyle.default
        style.lowercase = true
        let words = WordTranscript(engine: "t", source: "a", words: [
            Word(text: "Hello", start: 0, end: 0.4), Word(text: "World.", start: 0.45, end: 0.9),
            Word(text: "Next", start: 2.0, end: 2.4)])
        let tl = TimelineBuilder.build(project: Self.project(cuts: []), words: words, captions: nil, style: style)
        #expect(tl.captions.map(\.text) == ["hello world", "next"])
    }

    @Test func mapsByTimeWithoutWords() {
        let cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 4, out: 6)]
        let cards = [CaptionCard(text: "in", start: 4.5, end: 5.0), CaptionCard(text: "across", start: 1.5, end: 4.5)]
        let tl = TimelineBuilder.build(project: Self.project(cuts: cuts), words: nil, captions: cards, style: .default)
        #expect(tl.captions == [RenderTimeline.Caption(text: "in", start: 2.5, end: 3.0)])
    }

    @Test func shortCardsKeepTheirWords() {
        let words = [Word(text: "so", start: 1.0, end: 1.1), Word(text: "it", start: 2.0, end: 2.1),
                     Word(text: "works", start: 2.12, end: 2.8)]
        let cards = [CaptionCard(text: "so", start: 1.0, end: 1.1, firstWord: 0, lastWord: 0),
                     CaptionCard(text: "it", start: 2.0, end: 2.1, firstWord: 1, lastWord: 1),
                     CaptionCard(text: "works", start: 2.12, end: 2.8, firstWord: 2, lastWord: 2)]
        let cuts = [Cut(id: "c1", source: "a", in: 0, out: 3)]
        let out = TimelineBuilder.holdShortCards(
            TimelineBuilder.closeGaps(TimelineBuilder.mapCards(cards, words: words, map: TimelineMap(cuts: cuts),
                                                               sourceId: "a", lowercase: false).map(\.caption)),
            duration: 3)
        #expect(out.map(\.text) == ["so", "it", "works"])
        #expect(abs(out[0].end - 1.25) < 1e-9)  // isolated: held for the minimum
        #expect(abs(out[1].end - 2.12) < 1e-9)  // followed closely: stops at the next card
    }

    @Test func closesShortGaps() {
        let tl = TimelineBuilder.build(project: Self.project(cuts: []), words: Self.words(6),
                                       captions: [CaptionCard(text: "a", start: 0, end: 0.4, firstWord: 0, lastWord: 0),
                                                  CaptionCard(text: "b", start: 0.5, end: 0.9, firstWord: 1, lastWord: 1)],
                                       style: .default)
        #expect(tl.captions.map(\.end) == [0.5, 0.9])
    }
}
