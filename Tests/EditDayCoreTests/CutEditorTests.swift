import Foundation
import Testing
@testable import EditDayCore

@Suite struct CutEditorTests {
    /// 8 words, 0.4 s each, 0.1 s apart, starting at 1.0; source 10 s; one cut covering the speech + pads.
    let words: [Word] = (0..<8).map { i in
        Word(text: "w\(i)", start: 1.0 + Double(i) * 0.5, end: 1.4 + Double(i) * 0.5)
    }
    let cuts = [Cut(id: "c1", source: "a", in: 0.9, out: 5.05)]

    @Test func removeMiddleWordsOnlyRemovesThem() {
        let out = CutEditor.removeWords(3...4, words: words, cuts: cuts, sourceId: "a")
        let kept = CutEditor.keptMask(words: words, cuts: out, sourceId: "a")
        #expect(kept == [true, true, true, false, false, true, true, true])
        #expect(out.count == 2 && out[0].id == "c1" && out[1].id != "c1")
        #expect(out[0].in == 0.9 && out[1].out == 5.05)
        // The join keeps a little pause after w2 and before w5 but never reaches into them.
        #expect(out[0].out >= words[2].end && out[0].out <= words[3].start)
        #expect(out[1].in <= words[5].start && out[1].in >= words[4].end)
    }

    @Test func removeHeadAndTail() {
        let head = CutEditor.removeWords(0...1, words: words, cuts: cuts, sourceId: "a")
        #expect(CutEditor.keptMask(words: words, cuts: head, sourceId: "a") == [false, false] + Array(repeating: true, count: 6))
        #expect(head.count == 1 && head[0].in > words[1].end - 0.01)
        let tail = CutEditor.removeWords(6...7, words: words, cuts: cuts, sourceId: "a")
        #expect(CutEditor.keptMask(words: words, cuts: tail, sourceId: "a") == Array(repeating: true, count: 6) + [false, false])
        #expect(CutEditor.removeWords(0...7, words: words, cuts: cuts, sourceId: "a").isEmpty)
    }

    @Test func restoreUndoesRemove() {
        let removed = CutEditor.removeWords(3...4, words: words, cuts: cuts, sourceId: "a")
        let restored = CutEditor.restoreWords(3...4, words: words, cuts: removed, sourceId: "a")
        #expect(CutEditor.keptMask(words: words, cuts: restored, sourceId: "a") == Array(repeating: true, count: 8))
        #expect(restored.count == 1 && restored[0].id == "c1")  // merged with both neighbours
        #expect(abs(restored[0].in - 0.9) < 1e-9 && abs(restored[0].out - 5.05) < 1e-9)
    }

    @Test func restoreSingleWordInsideRemovedGap() {
        let removed = CutEditor.removeWords(2...5, words: words, cuts: cuts, sourceId: "a")
        let restored = CutEditor.restoreWords(4...4, words: words, cuts: removed, sourceId: "a")
        let mask = CutEditor.keptMask(words: words, cuts: restored, sourceId: "a")
        #expect(mask == [true, true, false, false, true, false, true, true])
        #expect(restored.count == 3)
        // Ordered by source time, and the restored range does not reach into its removed neighbours.
        #expect(zip(restored, restored.dropFirst()).allSatisfy { $0.out <= $1.in })
        #expect(restored[1].in >= words[3].end && restored[1].out <= words[5].start)
    }

    @Test func uncutProjectAndOtherSourcesUntouched() {
        var project = Project.new(id: "p", title: "p")
        project.sources = [Source(id: "a", mediaId: "m", path: "media/a.mov", role: .talent, duration: 10)]
        let base = TimelineBuilder.effectiveCuts(project)
        let other = Cut(id: "b1", source: "b", in: 0, out: 1)
        let out = CutEditor.removeWords(0...0, words: words, cuts: base + [other], sourceId: "a")
        #expect(out.last == other)
        #expect(CutEditor.keptMask(words: words, cuts: out, sourceId: "a").first == false)
        #expect(CutEditor.removeWords(9...12, words: words, cuts: cuts, sourceId: "a") == cuts)
    }

    @Test func restoreDoesNotStretchAcrossALongSilence() {
        let far = [Word(text: "a", start: 1.0, end: 1.4), Word(text: "b", start: 3.4, end: 3.8),
                   Word(text: "c", start: 5.8, end: 6.2)]
        let removed = [Cut(id: "c1", source: "a", in: 0.9, out: 1.55), Cut(id: "c2", source: "a", in: 5.7, out: 6.35)]
        let out = CutEditor.restoreWords(1...1, words: far, cuts: removed, sourceId: "a")
        #expect(out.count == 3)
        #expect(out[0] == removed[0] && out[2] == removed[1])
        #expect(abs(out[1].in - 3.3) < 1e-9 && abs(out[1].out - 3.95) < 1e-9)
    }

    @Test func restoreIntoEmptyAppendsCut() {
        let out = CutEditor.restoreWords(2...2, words: words, cuts: [], sourceId: "a", sourceDuration: 10)
        #expect(out.count == 1 && out[0].id == "c1")
        #expect(CutEditor.keptMask(words: words, cuts: out, sourceId: "a")[2])
    }
}

@Suite struct PlayheadMappingTests {
    @Test func mapsThroughSourceTime() {
        let old = TimelineMap(cuts: [Cut(id: "c1", source: "a", in: 0, out: 10)])
        let new = TimelineMap(cuts: [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 4, out: 10)])
        #expect(new.outputTime(mapping: 1, from: old) == 1)
        #expect(new.outputTime(mapping: 5, from: old) == 3)
        #expect(new.outputTime(mapping: 3, from: old) == 2)  // removed instant → next kept range
        #expect(new.outputTime(mapping: 50, from: old) == new.duration)
    }
}

@Suite struct CaptionOverrideTests {
    let words = [Word(text: "Hello", start: 0, end: 0.4), Word(text: "there", start: 0.5, end: 0.9),
                 Word(text: "big", start: 1.0, end: 1.4), Word(text: "world", start: 1.5, end: 1.9)]
    let cards = [CaptionCard(text: "Hello there", start: 0, end: 0.9, firstWord: 0, lastWord: 1),
                 CaptionCard(text: "big world", start: 1.0, end: 1.9, firstWord: 2, lastWord: 3)]

    func project(_ overrides: [Captions.Override]) -> Project {
        var p = Project.new(id: "p", title: "p")
        p.sources = [Source(id: "a", mediaId: "m", path: "a.mov", role: .talent, duration: 2)]
        p.captions.overrides = overrides
        return p
    }

    @Test func appliesByIndexAndByStart() {
        let t = WordTranscript(engine: "x", source: "a", words: words)
        let byIndex = TimelineBuilder.buildDetailed(project: project([.init(card: 1, text: "BIG World")]), words: t,
                                                    captions: cards, style: .default)
        #expect(byIndex.timeline.captions.map(\.text) == ["Hello there", "BIG World"])
        #expect(byIndex.captionCards == [0, 1])
        // Anchored by start: the stale index 0 is ignored, the card starting at 1.0 gets it.
        let anchored = TimelineBuilder.build(project: project([.init(card: 0, text: "Mega", start: 1.05)]), words: t,
                                             captions: cards, style: .default)
        #expect(anchored.captions.map(\.text) == ["Hello there", "Mega"])
        // Orphan (no card near start) is ignored; empty text hides the card.
        let orphan = TimelineBuilder.build(project: project([.init(card: 0, text: "x", start: 7)]), words: t,
                                           captions: cards, style: .default)
        #expect(orphan.captions.map(\.text) == ["Hello there", "big world"])
        let hidden = TimelineBuilder.build(project: project([.init(card: 0, text: "")]), words: t, captions: cards, style: .default)
        #expect(hidden.captions.map(\.text) == ["big world"])
    }

    @Test func appliesWithoutWordsAndSettingReplaces() throws {
        let tl = TimelineBuilder.build(project: project([.init(card: 0, text: "Hi")]), words: nil, captions: cards, style: .default)
        #expect(tl.captions.first?.text == "Hi")
        let set1 = try #require(CaptionOverrides.setting("A", card: 1, in: [], cards: cards))
        let set2 = try #require(CaptionOverrides.setting("B", card: 1, in: set1, cards: cards))
        #expect(set2 == [Captions.Override(card: 1, text: "B", start: 1.0, end: 1.9)])
        #expect(CaptionOverrides.setting("C", card: 5, in: [], cards: cards) == nil)
        #expect(CaptionOverrides.clearing(card: 1, in: set2, cards: cards).isEmpty)
    }

    @Test func overrideIsOrphanedWhenTheCardEndMoved() throws {
        let set = try #require(CaptionOverrides.setting("BIG WORLD", card: 1, in: [], cards: cards))
        // Regrouped: the trailing word (0.15 s) moved to its own card. Same start, shorter card.
        let regrouped = [cards[0], CaptionCard(text: "big", start: 1.0, end: 1.75),
                         CaptionCard(text: "world", start: 1.75, end: 1.9)]
        #expect(CaptionOverrides.resolve(set, cards: regrouped).isEmpty)
        #expect(CaptionOverrides.resolve(set, cards: cards) == [1: "BIG WORLD"])
        let jittered = [cards[0], CaptionCard(text: "big world", start: 1.04, end: 1.93)]
        #expect(CaptionOverrides.resolve(set, cards: jittered) == [1: "BIG WORLD"])
    }

    @Test func overrideRoundTripsJSON() throws {
        let o = Captions.Override(card: 2, text: "x", start: 1.5, end: 2.1)
        let back = try JSONDecoder().decode(Captions.Override.self, from: JSONEncoder().encode(o))
        #expect(back == o)
    }
}

@Suite struct ProjectSnapshotTests {
    @Test func fnvKnownVectors() {
        #expect(ProjectSnapshot.digest(of: Data()) == "cbf29ce484222325")
        #expect(ProjectSnapshot.digest(of: Data("a".utf8)) == "af63dc4c8601ec8c")
    }

    @Test func digestSaveRejectsHandEdit() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try ProjectStore.create(at: tmp.url.appendingPathComponent("p"), project: .new(id: "p", title: "P"))
        let snap = try store.loadSnapshot()
        #expect(snap.version == 0 && snap.digest.count == 16)
        var edited = snap.project
        edited.title = "New"
        let saved = try store.save(edited, expectedVersion: 0, expectedDigest: snap.digest, command: "rename")
        #expect(saved.version == 1)
        #expect(try store.loadSnapshot() == saved || (try store.loadSnapshot()).digest == saved.digest)
        // Stale version → conflict.
        #expect(throws: StoreError.conflict(expected: 0, found: 1)) {
            try store.save(edited, expectedVersion: 0, expectedDigest: snap.digest)
        }
        // Hand edit keeping the version → modifiedExternally.
        var text = try String(contentsOf: store.projectFile, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"New\"", with: "\"Hand\"")
        try text.write(to: store.projectFile, atomically: true, encoding: .utf8)
        #expect(throws: StoreError.modifiedExternally(path: store.projectFile.path)) {
            try store.save(edited, expectedVersion: 1, expectedDigest: saved.digest)
        }
        let fresh = try store.loadSnapshot()
        #expect(fresh.version == 1 && fresh.project.title == "Hand" && fresh.digest != saved.digest)
    }

    @Test func wordsRestoredInTheMiddleOfACutLookLikeTheirClip() {
        let words = (0..<20).map { Word(text: "w\($0)", start: Double($0), end: Double($0) + 0.8) }
        var clip = Cut(id: "c1", source: "a", in: 0, out: 20)
        clip.speed = 2
        clip.adjust = ColorAdjust(exposure: 0.4)
        let cut = CutEditor.removeWords(5...14, words: words, cuts: [clip], sourceId: "a")
        let restored = CutEditor.restoreWords(9...9, words: words, cuts: cut, sourceId: "a", sourceDuration: 20)
        #expect(restored.count == 3)
        #expect(restored.allSatisfy { $0.speed == 2 && $0.adjust?.exposure == 0.4 })
    }
}
