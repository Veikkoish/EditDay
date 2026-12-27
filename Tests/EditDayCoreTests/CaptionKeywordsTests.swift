import Foundation
import Testing
@testable import EditDayCore

/// Marked words stay on their word through everything that happens to captions.
@Suite struct CaptionKeywordsTests {
    private static let one = [Cut(id: "c1", source: "a", in: 0, out: 6)]

    /// Shown words that are keywords, in order.
    private func marked(_ d: TimelineBuilder.Detailed) -> [String] {
        d.timeline.captions.flatMap { CaptionWords.timed($0).filter(\.isKeyword).map(\.text) }
    }

    private func project(_ change: (inout Project) -> Void = { _ in }) -> Project {
        var p = TimelineBuilderTests.project(cuts: Self.one)
        change(&p)
        return p
    }

    private func build(_ p: Project, words: WordTranscript = CaptionWordsTests.words, captions: [CaptionCard]? = nil) -> TimelineBuilder.Detailed {
        TimelineBuilder.buildDetailed(project: p, words: words, captions: captions, style: .default)
    }

    @Test func markAndUnmarkByWordAndByPlace() throws {
        var p = project()
        CaptionKeywords.set(true, words: [1, 4], in: CaptionWordsTests.words, project: &p)
        #expect(p.captions.keywords.map(\.text) == ["big", "works"] && marked(build(p)) == ["big", "works"])
        CaptionKeywords.set(true, words: [1], in: CaptionWordsTests.words, project: &p)
        #expect(p.captions.keywords.count == 2, "not twice")
        let first = try #require(build(p).timeline.captions.first)
        let done1 = CaptionKeywords.set(false, places: [1], of: first, words: CaptionWordsTests.words, in: &p)
        #expect(done1)
        let done2 = CaptionKeywords.set(true, places: [0, 2], of: first, words: CaptionWordsTests.words, in: &p)
        #expect(done2)
        #expect(marked(build(p)) == ["the", "one", "works"])
        CaptionKeywords.set(false, words: [0, 2, 4], in: CaptionWordsTests.words, project: &p)
        #expect(p.captions.keywords.isEmpty)
        let done3 = CaptionKeywords.set(true, places: [9], of: first, words: CaptionWordsTests.words, in: &p)
        #expect(!done3)
    }

    @Test func surviveCorrectionsRegroupingSplitsMergesAndCuts() throws {
        var p = project()
        CaptionKeywords.set(true, words: [1], in: CaptionWordsTests.words, project: &p)
        var corrected = CaptionWordsTests.words
        corrected.words[1].text = "huge"
        #expect(marked(build(p, words: corrected)) == ["huge"])
        let single = CaptionGrouper.group(CaptionWordsTests.words.words, options: CaptionOptions(maxWords: 1))
        #expect(marked(build(p, captions: single)) == ["big"])
        var split = p, merged = p, cut = p
        split.captions.boundaries = [.init(op: .split, at: 1.3)]
        merged.captions.boundaries = [.init(op: .merge, at: 4)]
        #expect(marked(build(split)) == ["big"] && build(split).timeline.captions.count == build(p).timeline.captions.count + 1)
        #expect(marked(build(merged)) == ["big"])
        cut.cuts = [Cut(id: "c1", source: "a", in: 1.65, out: 6)]
        #expect(marked(build(cut)).isEmpty && CaptionKeywords.unseen(in: cut, words: CaptionWordsTests.words, timeline: build(cut).timeline) == ["big"])
        cut.cuts = Self.one
        #expect(marked(build(cut)) == ["big"], "back with its word")
    }

    /// Another engine hears the word a little earlier, or not at all.
    @Test func aNewTranscriptFindsTheSameWordOrNone() {
        var p = project()
        CaptionKeywords.set(true, words: [1], in: CaptionWordsTests.words, project: &p)
        var again = CaptionWordsTests.words
        again.words[1].start = 1.21
        #expect(marked(build(p, words: again)) == ["big"])
        again.words[1].text = "pig"
        #expect(marked(build(p, words: again)).isEmpty, "never on a neighbour")
        // The same time in another recording is another word.
        again = CaptionWordsTests.words
        for i in again.words.indices { again.words[i].source = "b" }
        #expect(CaptionKeywords.located(p.captions.keywords, in: again).isEmpty)
    }

    /// Transcribing the timeline names the recording on every word, and the transcript may start with another one.
    @Test func marksKeepTheirRecordingWhenTheTimelineIsTranscribed() {
        var p = project()
        CaptionKeywords.set(true, words: [1], in: CaptionWordsTests.words, project: &p)
        #expect(p.captions.keywords.first?.source == "a")
        var named = CaptionWordsTests.words
        for i in named.words.indices { named.words[i].source = "a" }
        named.source = "b"
        #expect(CaptionKeywords.located(p.captions.keywords, in: named) == [1: ["big"]])
        named.words[1].source = nil
        #expect(CaptionKeywords.located(p.captions.keywords, in: named).isEmpty, "now it is a word of b")
        // Marked on named words, found on words without a name.
        var old = CaptionWordsTests.words
        #expect(CaptionKeywords.located(p.captions.keywords, in: old) == [1: ["big"]])
        old.source = nil
        #expect(CaptionKeywords.located(p.captions.keywords, in: old) == [1: ["big"]])
        #expect(CaptionKeywords.located([.init(start: 1.3, text: "big")], in: CaptionWordsTests.words) == [1: ["big"]], "written by hand")
    }

    @Test func typedTextKeepsAndTakesMarks() throws {
        var p = project { $0.captions.overrides = [.init(card: 0, text: "one really big thing")] }
        CaptionKeywords.set(true, words: [1], in: CaptionWordsTests.words, project: &p)
        #expect(marked(build(p)) == ["big"])
        // "really" was never heard: it hangs on a word beside it, and only itself is marked.
        let caption = try #require(build(p).timeline.captions.first)
        let done4 = CaptionKeywords.set(true, places: [1], of: caption, words: CaptionWordsTests.words, in: &p)
        #expect(done4)
        #expect(marked(build(p)) == ["really", "big"])
        let now = try #require(build(p).timeline.captions.first)
        let done5 = CaptionKeywords.set(false, places: [2], of: now, words: CaptionWordsTests.words, in: &p)
        #expect(done5)
        #expect(marked(build(p)) == ["really"])
        // The second word of a name that was heard as one.
        p = project { $0.captions.overrides = [.init(card: 0, text: "the New York one")] }
        let name = try #require(build(p).timeline.captions.first)
        let marksCity = CaptionKeywords.set(true, places: [2], of: name, words: CaptionWordsTests.words, in: &p)
        #expect(marksCity && marked(build(p)) == ["York"])
    }

    @Test func captionsTheUserMovesKeepTheirMarks() throws {
        var p = project()
        CaptionKeywords.set(true, words: [2], in: CaptionWordsTests.words, project: &p)
        func id(_ n: Int) -> String { build(p).timeline.captions[n].id }
        // Split at frame 45 (1.5 s): "the big" | "one".
        try PrecisionOverlay.apply(.split(.caption(id(0)), 45), project: &p, timeline: build(p).timeline)
        #expect(build(p).timeline.captions.prefix(2).map(\.text) == ["the big", "one"] && marked(build(p)) == ["one"])
        let moved = build(p).timeline.captions[1]
        let isMoved = try PrecisionGroup.apply(.moveMany([.caption(moved.id)], by: 1), project: &p, timeline: build(p).timeline)
        #expect(isMoved)
        #expect(marked(build(p)) == ["one"])
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let text = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
        #expect(marked(build(saved)) == ["one"] && !text.contains("\"word\""), "the place in the transcript is not saved")
        PrecisionOverlay.ripple(project: &p, removed: 0..<0.5, insertedDuration: 0)
        #expect(marked(build(p)) == ["one"])
        // Marks on a moved caption are its own.
        let left = build(p).timeline.captions[0]
        let done6 = CaptionKeywords.set(true, places: [0], of: left, words: nil, in: &p)
        #expect(left.isManual && done6)
        #expect(marked(build(p)) == ["the", "one"])
        #expect(build(p).timeline.captions[0] != left, "a new mark is a change to draw")
        CaptionKeywords.clear(&p)
        #expect(marked(build(p)).isEmpty)
        // An older one, typed by hand, without times.
        p.captions.manual = [.init(text: "typed here", start: 0, end: 1)]
        p.captions.manual[0].manual = true
        let done7 = CaptionKeywords.set(true, places: [1], of: p.captions.manual[0], words: nil, in: &p)
        #expect(done7)
        #expect(p.captions.manual[0].tokens?.map(\.keyword) == [nil, true])
    }

    @Test func speedKeepsMarksOfMovedCaptions() {
        var p = project()
        p.captions.manual = [.init(text: "hi", start: 2, end: 3)]
        p.captions.manual[0].tokens = [Token(text: "hi", start: 2, keyword: true)]
        p.captions.manual[0].manual = true
        _ = ClipSpeedEditing.setSpeed(2, ids: ["c1"], project: &p)
        #expect(p.captions.manual[0].tokens?.first?.keyword == true && p.captions.manual[0].tokens?.first?.start == 1)
    }

    /// Splitting a caption that was typed over keeps what was typed.
    @Test func splittingATypedCaptionKeepsItsText() throws {
        var p = project { $0.captions.overrides = [.init(card: 0, text: "My HUGE one!")] }
        let id = try #require(build(p).timeline.captions.first?.id)
        try PrecisionOverlay.apply(.split(.caption(id), 45), project: &p, timeline: build(p).timeline)
        #expect(build(p).timeline.captions.prefix(2).map(\.text) == ["My HUGE", "one!"])
    }
}
