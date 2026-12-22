import Foundation
import Testing
@testable import EditDayCore

@Suite struct RoughcutTests {
    /// Words 0.3 s long, 0.1 s apart, starting at `t0`.
    static func words(_ text: String, from t0: Double = 0) -> [Word] {
        text.split(separator: " ").enumerated().map { i, w in
            Word(text: String(w), start: t0 + Double(i) * 0.4, end: t0 + Double(i) * 0.4 + 0.3)
        }
    }

    static func text(_ words: [Word], _ r: ClosedRange<Int>) -> String {
        words[r].map(\.text).joined(separator: " ")
    }

    @Test func trimsHeadAndTail() throws {
        let w = Self.words("hello there friend", from: 2)  // 2.0 … 3.1
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: 6)
        #expect(r.cuts.count == 1)
        let c = try #require(r.cuts.first)
        #expect(c.id == "c1" && c.source == "a")
        #expect(abs(c.in - 1.9) < 1e-9 && abs(c.out - 3.25) < 1e-9)
        #expect(r.removed.map(\.reason) == [.head, .tail])
        #expect(abs(r.keptDuration + r.removedDuration - 6) < 1e-9)
    }

    @Test func shortGapsUntouched() {
        var w = Self.words("one two three")
        w += Self.words("four five", from: w[2].end + 0.6)   // gap exactly 0.6
        w += Self.words("six seven", from: w[4].end + 0.55)
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w[6].end + 0.15)
        #expect(r.cuts.count == 1)
        #expect(r.removed.filter { $0.reason == .silence }.isEmpty)
        #expect(r.removed.isEmpty)
    }

    @Test func longGapShrinksToKeepGap() throws {
        var w = Self.words("one two three")
        let gapStart = w[2].end
        w += Self.words("four five", from: gapStart + 2.0)
        let total = w[4].end + 0.15
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: total)
        #expect(r.cuts.count == 2)
        let s = try #require(r.removed.first { $0.reason == .silence })
        #expect(abs(s.start - (gapStart + 0.15)) < 1e-9)
        #expect(abs(s.end - (gapStart + 2.0 - 0.10)) < 1e-9)
        #expect(abs(r.keptDuration - (total - 1.75)) < 1e-9)   // 2.0 gap → 0.25 kept
        let map = TimelineMap(cuts: r.cuts)
        let outGap = (map.outputTime(forSource: "a", time: w[3].start) ?? 0) - (map.outputTime(forSource: "a", time: gapStart) ?? 0)
        #expect(abs(outGap - 0.25) < 1e-9)
    }

    @Test func longGapKeptWhenSilencesDoNotCoverIt() {
        var w = Self.words("one two")
        w += Self.words("three four", from: w[1].end + 2.0)
        let gap = w[1].end...w[2].start
        let half = gap.lowerBound...(gap.lowerBound + 1.0)
        let kept = Roughcut.plan(words: w, silences: [half], sourceId: "a", sourceDuration: w[3].end)
        #expect(kept.removed.allSatisfy { $0.reason != .silence })
        let cut = Roughcut.plan(words: w, silences: [gap], sourceId: "a", sourceDuration: w[3].end)
        #expect(cut.removed.contains { $0.reason == .silence })
    }

    /// Recognition put "two" 0.2 s late and ended "one" 0.1 s early; the cut must not clip either.
    @Test func cutsFollowTheSoundWhereWordTimesAreOff() {
        let words = [Word(text: "One.", start: 1, end: 1.4), Word(text: "Two.", start: 4.2, end: 4.6)]
        let silences = [0...0.9, 1.5...4.0, 4.8...6].map { (r: ClosedRange<Double>) in r }
        let cuts = Roughcut.plan(words: words, silences: silences, sourceId: "a", sourceDuration: 6).cuts
        #expect(cuts.count == 2)
        #expect(cuts[0].in < 0.9 && cuts[0].out > 1.5 && cuts[1].in < 4.0 && cuts[1].out > 4.8)
        // Sound far from a word is not part of it.
        let far = Roughcut.plan(words: words, silences: [0...0.5, 2.5...3.5, 5.2...6], sourceId: "a", sourceDuration: 6)
        #expect(abs(far.cuts[0].in - 0.9) < 0.001)
    }

    /// "Two" was timed half a second before it is heard: no dead air in front of it.
    @Test func aWordTimedInsideSilenceStartsNearItsSound() {
        let words = [Word(text: "One.", start: 1, end: 1.4), Word(text: "Two", start: 3.5, end: 3.6), Word(text: "three.", start: 4.2, end: 4.6)]
        let cuts = Roughcut.plan(words: words, silences: [0...1, 1.4...4.0, 4.6...6], sourceId: "a", sourceDuration: 6).cuts
        #expect(cuts.count == 2 && cuts[1].in > 3.7 && cuts[1].in < 3.95)
    }

    @Test func immediateRetakeKeepsLast() throws {
        let w = Self.words("okay. so how does the network know so how does the network know it's really you")
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last?.end ?? 0)
        #expect(r.retakes == [RetakeInfo(droppedWords: 1...6, keptWords: 7...12)])
        let removed = try #require(r.removed.first { $0.reason == .retake })
        let map = TimelineMap(cuts: r.cuts)
        #expect(map.outputTime(forSource: "a", time: w[3].start + 0.1) == nil)
        #expect(map.outputTime(forSource: "a", time: w[7].start + 0.05) != nil)
        #expect(removed.start >= w[0].end && removed.end <= w[7].start)
        // The removal spans the whole dropped attempt: no fragment of "so … know" (words 1–6) survives.
        #expect(removed.start <= w[1].start && removed.end >= w[6].end)
    }

    @Test func retakeJoinNeverKeepsDroppedFragments() throws {
        // Tight timing: 0.02 s gaps, so the 0.15 s / 0.10 s join pads would reach into the dropped attempt.
        let text = "okay. so how does the network know so how does the network know it's really you"
        let w = text.split(separator: " ").enumerated().map { i, t in
            Word(text: String(t), start: Double(i) * 0.32, end: Double(i) * 0.32 + 0.3)
        }
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last?.end ?? 0)
        let retake = try #require(r.retakes.first)
        #expect(retake.droppedWords == 1...6)
        let removed = try #require(r.removed.first { $0.reason == .retake })
        #expect(removed.start <= w[1].start && removed.end >= w[6].end)
        let map = TimelineMap(cuts: r.cuts)
        for i in 1...6 {
            #expect(map.outputTime(forSource: "a", time: w[i].start + 0.01) == nil, "word \(i) leaks")
            #expect(map.outputTime(forSource: "a", time: w[i].end - 0.01) == nil, "word \(i) leaks")
        }
        #expect(map.outputTime(forSource: "a", time: w[7].start) != nil)
    }

    @Test func retakeAtVeryStartFallsIntoHead() {
        let w = Self.words("so how does the network know so how does the network know it's really you")
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last?.end ?? 0)
        #expect(r.retakes == [RetakeInfo(droppedWords: 0...5, keptWords: 6...11)])
        #expect(abs((r.cuts.first?.in ?? 0) - (w[6].start - 0.10)) < 1e-9)
    }

    @Test func simFalseStart() throws {
        let w = Self.words("and produces a response. The phone sends the only, the phone only sends that response back. Meanwhile the network")
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last?.end ?? 0)
        let retake = try #require(r.retakes.first)
        #expect(r.retakes.count == 1)
        #expect(Self.text(w, retake.droppedWords) == "The phone sends the only,")
        #expect(Self.text(w, retake.keptWords) == "the phone")
        let map = TimelineMap(cuts: r.cuts)
        #expect(map.outputTime(forSource: "a", time: w[6].start + 0.15) == nil)   // "sends" (dropped)
        #expect(map.outputTime(forSource: "a", time: w[9].start + 0.15) != nil)   // "the" (kept copy)
        #expect(map.outputTime(forSource: "a", time: w[3].start + 0.15) != nil)   // "response."
    }

    @Test func normalTextUnchanged() {
        let w = Self.words("the network sends a random challenge to the phone and the phone answers it. Then the network checks the answer")
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last.map { $0.end + 0.15 } ?? 0)
        #expect(r.retakes.isEmpty)
        #expect(r.removed.isEmpty)
        #expect(r.cuts.count == 1)
    }

    @Test func deliberateRepetitionIsNotRetake() {
        let w = Self.words("it failed. Again and again and again, the phone retries")
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last?.end ?? 0)
        #expect(r.retakes.isEmpty)
        #expect(r.removed.isEmpty)
    }

    @Test func completedSentenceRepeatIsNotRetake() {
        // A finished sentence later repeated with a pause is a deliberate repeat, not a retake (conservative).
        var w = Self.words("this is the key. It matters")
        w += Self.words("this is the key to everything", from: (w.last?.end ?? 0) + 0.5)
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last?.end ?? 0)
        #expect(r.retakes.isEmpty)
    }

    @Test func deliberateSentenceRepeatKept() {
        // Punctuated: the first copy is a finished sentence.
        let a = Self.words("you know what? never give up. never give up. that is the whole idea")
        let ra = Roughcut.plan(words: a, silences: nil, sourceId: "a", sourceDuration: a.last?.end ?? 0)
        #expect(ra.retakes.isEmpty)
        // Unpunctuated (whisper) with pauses around the second copy: same length, both end at a pause.
        var b = Self.words("never give up")
        b += Self.words("never give up", from: (b.last?.end ?? 0) + 0.6)
        b += Self.words("that is the whole idea", from: (b.last?.end ?? 0) + 0.6)
        let rb = Roughcut.plan(words: b, silences: nil, sourceId: "a", sourceDuration: b.last?.end ?? 0)
        #expect(rb.retakes.isEmpty)
    }

    @Test func completeSentencePauseSameSentenceKept() {
        // No punctuation, a pause between: the copies are equally long, so it is a deliberate repeat.
        var w = Self.words("the network checks the answer")
        w += Self.words("the network checks the answer", from: (w.last?.end ?? 0) + 0.8)
        w += Self.words("then it lets you in", from: (w.last?.end ?? 0) + 0.8)
        let rw = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last?.end ?? 0)
        #expect(rw.retakes.isEmpty)
        // Later clause only one token longer: still unsure, keep. (An attempt ending in "the" is sure: RetakeDetectorTests.)
        var v = Self.words("the network checks every answer")
        v += Self.words("the network checks every answer twice", from: (v.last?.end ?? 0) + 0.8)
        v += Self.words("then it lets you in", from: (v.last?.end ?? 0) + 0.8)
        let rv = Roughcut.plan(words: v, silences: nil, sourceId: "a", sourceDuration: v.last?.end ?? 0)
        #expect(rv.retakes.isEmpty)
    }

    @Test func unpunctuatedCutOffAttemptDropped() throws {
        // Whisper-style: no punctuation; the attempt stops mid-phrase, the later copy runs on.
        var w = Self.words("the phone sends the")
        w += Self.words("the phone sends the answer back to the network", from: (w.last?.end ?? 0) + 0.6)
        let r = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w.last?.end ?? 0)
        #expect(r.retakes == [RetakeInfo(droppedWords: 0...3, keptWords: 4...7)])
    }

    @Test func silencesNilVsEmptyVsSparse() {
        var w = Self.words("one two")
        w += Self.words("three four", from: w[1].end + 2.0)
        let gap = w[1].end...w[2].start
        // nil: detector not run, word timing decides.
        let none = Roughcut.plan(words: w, silences: nil, sourceId: "a", sourceDuration: w[3].end)
        #expect(none.removed.contains { $0.reason == .silence } && !none.silenceDetectorUnreliable)
        // Empty with a long gap: detector not trusted, word timing decides, flagged.
        let empty = Roughcut.plan(words: w, silences: [], sourceId: "a", sourceDuration: w[3].end)
        #expect(empty.removed.contains { $0.reason == .silence } && empty.silenceDetectorUnreliable)
        // Empty without long gaps: nothing to doubt.
        let short = Self.words("one two three")
        #expect(!Roughcut.plan(words: short, silences: [], sourceId: "a", sourceDuration: 2).silenceDetectorUnreliable)
        // Sparse: 65 % coverage removes, 50 % keeps.
        let len = gap.upperBound - gap.lowerBound
        let most = Roughcut.plan(words: w, silences: [gap.lowerBound...(gap.lowerBound + 0.65 * len)], sourceId: "a",
                                 sourceDuration: w[3].end)
        #expect(most.removed.contains { $0.reason == .silence } && !most.silenceDetectorUnreliable)
        let half = Roughcut.plan(words: w, silences: [gap.lowerBound...(gap.lowerBound + 0.5 * len)], sourceId: "a",
                                 sourceDuration: w[3].end)
        #expect(half.removed.allSatisfy { $0.reason != .silence })
    }

    @Test func emptyWordsRemovesEverything() {
        let r = Roughcut.plan(words: [], silences: nil, sourceId: "a", sourceDuration: 5)
        #expect(r.cuts.isEmpty && r.keptDuration == 0 && r.removedDuration == 5)
    }

    @Test func simGoldIntegration() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("refs/sim/transcript.gold.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let t = try JSONDecoder().decode(WordTranscript.self, from: Data(contentsOf: url))
        let duration = 115.205  // ffprobe of refs/sim/raw.mp4
        let r = Roughcut.plan(words: t.words, silences: nil, sourceId: t.source ?? "a", sourceDuration: duration)
        let by = [RemovalReason.head, .tail, .silence, .retake].map { "\($0.rawValue)=\(String(format: "%.2f", r.removedDuration($0)))" }
        print("SIM roughcut: kept \(String(format: "%.2f", r.keptDuration)) s, removed \(String(format: "%.2f", r.removedDuration)) s (\(by.joined(separator: " "))), cuts \(r.cuts.count)")
        for rt in r.retakes {
            print("  retake dropped: \"\(Self.text(t.words, rt.droppedWords))\" kept: \"\(Self.text(t.words, rt.keptWords))\"")
        }
        #expect(r.keptDuration >= 95 && r.keptDuration <= 112)
        #expect(r.retakes.contains { Self.text(t.words, $0.droppedWords) == "The phone sends the only," })
    }
}
