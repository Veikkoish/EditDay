import EditDayCore
import Foundation
import Testing
@testable import EditDayEval

private func w(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

@Test func werIdenticalIsZero() {
    let r = WERMetric.compute(reference: w("the quick brown fox"), hypothesis: w("The quick, brown fox."))
    #expect(r.wer == 0 && r.n == 4)
}

@Test func werSingleErrors() {
    let sub = WERMetric.compute(reference: w("a b c d"), hypothesis: w("a x c d"))
    #expect(sub.substitutions == 1 && sub.deletions == 0 && sub.insertions == 0 && sub.wer == 0.25)
    #expect(sub.topSubstitutions == [SubstitutionCount(ref: "b", hyp: "x", count: 1)])
    let del = WERMetric.compute(reference: w("a b c d"), hypothesis: w("a b d"))
    #expect(del.deletions == 1 && del.substitutions == 0 && del.insertions == 0)
    let ins = WERMetric.compute(reference: w("a b c d"), hypothesis: w("a b z c d"))
    #expect(ins.insertions == 1 && ins.substitutions == 0 && ins.deletions == 0)
}

@Test func werEdgeCases() {
    #expect(WERMetric.compute(reference: [], hypothesis: []).wer == 0)
    #expect(WERMetric.compute(reference: [], hypothesis: ["a"]).wer == 1)
    #expect(WERMetric.compute(reference: ["a", "b"], hypothesis: []).deletions == 2)
}

@Test func defaultNormalizerKeepsInnerApostropheAndHyphen() {
    #expect(Normalize.tokens(["Can't,", "one-way.", "'quoted'", "It’s"]) == ["can't", "one-way", "quoted", "it's"])
}

@Test func multiTokenWordsAreSplit() {
    #expect(Normalize.tokens(["one—two", "end..."]) == ["one", "two", "end"])
    let r = WERMetric.compute(reference: ["one—two three"], hypothesis: ["one", "two", "three"])
    #expect(r.wer == 0 && r.n == 3)
}

@Test func termAccuracyKaiVsKi() {
    let ref = w("called Ki and Ki never leaves the SIM")
    let hyp = w("called Kai and Ki never leaves the SIM")
    let s = TermAccuracy.compute(terms: ["Ki", "SIM", "eSIM"], reference: ref, hypothesis: hyp)
    #expect(s[0] == TermScore(term: "Ki", expected: 2, correct: 1))
    #expect(s[1] == TermScore(term: "SIM", expected: 1, correct: 1))
    #expect(s[2].expected == 0)
    #expect(TermAccuracy.percent(s) == 100 * 2.0 / 3.0)
}

private func card(_ t: String, _ a: Int, _ b: Int) -> CaptionCard {
    CaptionCard(text: t, start: 0, end: 0, firstWord: a, lastWord: b)
}

@Test func captionBoundaryF1Synthetic() {
    let words = "one two three four five six seven eight".split(separator: " ").enumerated()
        .map { Word(text: String($0.element), start: Double($0.offset), end: Double($0.offset) + 1) }
    let ref = [CaptionCard(text: "one two three", start: 0, end: 1), CaptionCard(text: "four five", start: 1, end: 2),
               CaptionCard(text: "six seven eight", start: 2, end: 3)]
    // Ref boundaries after words 2 and 4. Ours: after 2 (hit), after 5 (miss).
    let ours = [card("one two three", 0, 2), card("four five six", 3, 5), card("seven eight", 6, 7)]
    let r = CaptionMetrics.compute(reference: ref, ours: ours, ourWords: words)
    #expect(r.refBoundaries == 2 && r.ourBoundaries == 2 && r.matchedBoundaries == 1)
    #expect(r.boundaryF1 == 0.5)
    #expect(r.reference.histogram == [0, 1, 2, 0])
    #expect(r.ours.meanWords == 8.0 / 3.0)
    #expect(r.ours.oversizeShare == 0)
    // Perfect agreement.
    let same = [card("one two three", 0, 2), card("four five", 3, 4), card("six seven eight", 5, 7)]
    #expect(CaptionMetrics.compute(reference: ref, ours: same, ourWords: words).boundaryF1 == 1)
}

@Test func reportWriterIsShort() throws {
    let rows = ["apple", "whisper", "openai"].enumerated().map {
        EngineRow(engine: $0.element, words: 300, werRaw: 0.1 + Double($0.offset) * 0.01, werCorrected: 0.05, termAccuracyPercent: 80,
                  topSubstitutions: (0..<10).map { SubstitutionCount(ref: "r\($0)", hyp: "h\($0)", count: 10 - $0) })
    }
    let stats = CardStats(cards: 10, meanWords: 2.5, histogram: [1, 4, 5, 0], oversizeShare: 0.1)
    let rep = EvalReport(reference: "sim", engines: rows,
                         captions: CaptionReport(reference: stats, ours: stats, boundaryPrecision: 0.5, boundaryRecall: 0.5, boundaryF1: 0.5,
                                                 refBoundaries: 9, ourBoundaries: 9, matchedBoundaries: 5))
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("evalrep-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try EvalReportWriter.write(rep, markdownTo: dir.appendingPathComponent("eval/report.md"), jsonTo: dir.appendingPathComponent("eval/report.json"))
    let md = try String(contentsOf: dir.appendingPathComponent("eval/report.md"), encoding: .utf8)
    #expect(md.split(separator: "\n", omittingEmptySubsequences: false).count <= 40)
    #expect(md.contains("| apple | 300 |"))
    let back = try JSONDecoder().decode(EvalReport.self, from: Data(contentsOf: dir.appendingPathComponent("eval/report.json")))
    #expect(back == rep)
}
