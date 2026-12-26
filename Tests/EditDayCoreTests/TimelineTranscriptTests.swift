import Foundation
import Testing
@testable import EditDayCore

/// Clip b plays first, then a, then b again from an earlier point: overlapping clocks and reversed order.
struct TimelineTranscriptTests {
    let cuts = [Cut(id: "c1", source: "b", in: 5, out: 7), Cut(id: "c2", source: "a", in: 5, out: 7),
                Cut(id: "c3", source: "b", in: 1, out: 3)]
    var map: TimelineMap { TimelineMap(cuts: cuts) }
    /// One word every half second of output, 0.3 s long.
    let heard = WordTranscript(engine: "fake", words: (0..<12).map {
        Word(text: "w\($0)", start: Double($0) * 0.5 + 0.1, end: Double($0) * 0.5 + 0.4)
    })
    var words: [Word] { TimelineTranscript.anchor(heard, map: map).transcript.words }

    @Test func wordsLandWhereTheyWereHeard() throws {
        let result = TimelineTranscript.anchor(heard, map: map)
        #expect(result.dropped == 0 && result.transcript.source == nil)
        #expect(words.map(\.source) == ["b", "b", "b", "b", "a", "a", "a", "a", "b", "b", "b", "b"])
        for (i, word) in heard.words.enumerated() {
            let start = try #require(map.outputStart(ofWord: i, in: words, sourceId: ""))
            #expect(abs(start - word.start) < 1e-9)
            #expect(map.wordIndex(atOutput: word.start + 0.1, in: words, sourceId: "") == i)
        }
        let one = TimelineTranscript.anchor(heard, map: TimelineMap(cuts: [Cut(id: "c1", source: "a", in: 2, out: 9)])).transcript
        #expect(one.source == "a" && one.words.allSatisfy { $0.source == nil } && one.words[0].start == 2.1)
        #expect(TimelineTranscript.anchor(heard, map: TimelineMap(cuts: [])).transcript.words.isEmpty)
    }

    @Test func removeAndRestoreTouchOnlyTheWordsClip() {
        let removed = CutEditor.removeWords(5...6, words: words, cuts: cuts, sourceId: "")
        #expect(CutEditor.keptMask(words: words, cuts: removed, sourceId: "").enumerated().filter { !$0.element }.map(\.offset) == [5, 6])
        #expect(removed.first == cuts[0] && removed.last == cuts[2])
        let back = CutEditor.restoreWords(5...6, words: words, cuts: removed, sourceId: "", durations: ["a": 10, "b": 10])
        #expect(CutEditor.keptMask(words: words, cuts: back, sourceId: "").allSatisfy { $0 })
        #expect(back.map(\.source) == ["b", "a", "b"])
        #expect(abs(TimelineMap(cuts: back).duration - 6) < 1e-6)
    }

    /// Rejoining used to drop what was set on the second half.
    @Test func restoredWordsDoNotSwallowMarksOfTheNextClip() {
        var removed = CutEditor.removeWords(5...6, words: words, cuts: cuts, sourceId: "")
        let last = removed.lastIndex { $0.source == "a" }!
        removed[last].highlights = [PictureHighlight(id: "h1", rect: .init(x: 0.1, y: 0.1, width: 0.2, height: 0.2))]
        let back = CutEditor.restoreWords(5...6, words: words, cuts: removed, sourceId: "", durations: ["a": 10, "b": 10])
        #expect(back.map(\.source) == ["b", "a", "a", "b"] && back[1].highlights == nil && back[2].highlights?.count == 1)
        #expect(back[1].out == back[2].in && abs(TimelineMap(cuts: back).duration - 6) < 1e-6)
    }

    @Test func aWholeRemovedClipReturnsToItsPlace() {
        let removed = CutEditor.removeWords(4...7, words: words, cuts: cuts, sourceId: "")
        #expect(removed.map(\.id) == ["c1", "c3"])
        let back = CutEditor.restoreWords(4...7, words: words, cuts: removed, sourceId: "", durations: ["a": 10])
        #expect(back.map(\.source) == ["b", "a", "b"])
    }

    @Test func positionedClipsCloseUpAndReopen() {
        var placed = cuts
        for i in placed.indices { placed[i].outputStart = Double(i) * 2 }
        let removed = CutEditor.removeWords(4...7, words: words, cuts: placed, sourceId: "")
        #expect(removed.map(\.outputStart) == [0, 2])
        let back = CutEditor.restoreWords(4...7, words: words, cuts: removed, sourceId: "", durations: ["a": 10])
        let entries = TimelineMap(cuts: back).entries
        #expect(entries.map(\.sourceId) == ["b", "a", "b"])
        #expect(zip(entries, entries.dropFirst()).allSatisfy { abs($1.outputStart - $0.outputEnd) < 1e-6 })
    }

    @Test func captionCardsNeverSpanClips() {
        var mixed = words
        mixed.insert(Word(text: "-", start: 5.0, end: 5.05, source: "a"), at: 4)
        let cards = CaptionGrouper.group(mixed, options: CaptionOptions(maxWords: 3, maxChars: 40, splitGap: 0.5))
        for card in cards {
            let used = mixed[(card.firstWord ?? 0)...(card.lastWord ?? 0)]
            #expect(Set(used.map(\.source)).count == 1)
            #expect(card.end - card.start < 2)
        }
    }

    @Test func aCorrectionStaysInItsClip() {
        // Words 1 (b, 5.6) and 5 (a, 5.6) start at the same source time.
        var transcript = WordTranscript(engine: "fake", words: words)
        transcript.words[1].text = "chee"; transcript.words[5].text = "chee"
        let fixes = ManualCorrections.upsert([], word: 5, text: "Qi", in: transcript)
        let applied = ManualCorrections.apply(fixes, to: transcript, previousEngine: "fake")
        #expect(applied.transcript.words[1].text == "chee" && applied.transcript.words[5].text == "Qi")
        let undone = ManualCorrections.reconcile(applied.transcript, applied: applied.appliedList, corrections: [])
        #expect(undone.transcript == transcript)
        let old = [Transcript.Correction(word: 0, text: "x", original: "nothing", start: 5.6)]
        #expect(ManualCorrections.apply(old, to: transcript, previousEngine: nil).orphaned == 1)
    }

    @Test func oldWordFilesStillRead() throws {
        let word = try JSONDecoder().decode(Word.self, from: Data(#"{"text":"a","start":0,"end":1}"#.utf8))
        #expect(word.source == nil)
        #expect(!String(decoding: try JSONEncoder().encode(word), as: UTF8.self).contains("source"))
    }
}
