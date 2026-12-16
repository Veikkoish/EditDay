import EditDayCore
import Testing
@testable import EditDayEval

@Test func absentRunsFromPresentSpans() {
    let runs = CutawaysReference.absentRuns(present: [1...3, 3.3...5, 6...8], duration: 10, minDuration: 0.5)
    #expect(runs == [FaceAbsentRun(start: 0, end: 1), FaceAbsentRun(start: 5, end: 6), FaceAbsentRun(start: 8, end: 10)])
    #expect(CutawaysReference.absentRuns(present: [], duration: 2, minDuration: 0.5) == [FaceAbsentRun(start: 0, end: 2)])
}

@Test func timingRecallAndPrecision() {
    let cards = [CaptionCard(text: "alpha bravo", start: 0, end: 2), CaptionCard(text: "charlie delta", start: 2, end: 4),
                 CaptionCard(text: "echo foxtrot", start: 4, end: 6)]
    let words = ["um", "alpha", "bravo", "charlie", "delta", "echo", "foxtrot"].enumerated().map { (index: $0.offset, text: $0.element) }
    let runs = [FaceAbsentRun(start: 2, end: 4), FaceAbsentRun(start: 4, end: 6), FaceAbsentRun(start: 20, end: 21)]
    let r = CutawayMetrics.compute(runs: runs, refCards: cards, ourWords: words, ourCutaways: [3...4, 1...1])
    #expect(r.refRuns == 3 && r.mappedRuns == 2)
    #expect(r.hitRuns == 1 && r.hitCutaways == 1)
    #expect(r.recall == 0.5 && r.precision == 0.5)
}

@Test func timingWithoutCutawaysHasNoPrecision() {
    let cards = [CaptionCard(text: "alpha", start: 0, end: 1)]
    let r = CutawayMetrics.compute(runs: [FaceAbsentRun(start: 0, end: 1)], refCards: cards, ourWords: [(0, "alpha")], ourCutaways: [])
    #expect(r.recall == 0 && r.precision == nil)
}

@Test func brollReportRatios() {
    let r = BrollReport(edit: "e.mov", indexedFiles: 2, frames: 10, nonFaceSeconds: 8, matchedSeconds: 2, queries: 2, skippedNoText: 0, hitsAt3: 1)
    #expect(r.matchedShare == 0.25 && r.recallAt3 == 0.5)
}

@Test func timingWithoutRunsHasNoPrecisionOrRecall() {
    let r = CutawayMetrics.compute(runs: [], refCards: [], ourWords: [(0, "hello")], ourCutaways: [0...0])
    #expect(r.precision == nil && r.recall == nil && r.cutaways == 1)
}
