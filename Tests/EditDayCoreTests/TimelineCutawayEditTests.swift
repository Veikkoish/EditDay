import Foundation
import Testing
@testable import EditDayCore

@Suite struct TimelineCutawayEditTests {
    /// 12 words, word i spans [i, i + 0.8] in source time. Words 4 and 5 are cut.
    let words = (0..<12).map { Word(text: "w\($0)", start: Double($0), end: Double($0) + 0.8) }
    let cuts = [Cut(id: "c1", source: "s", in: 0, out: 3.9), Cut(id: "c2", source: "s", in: 5.9, out: 12)]
    var map: TimelineMap { TimelineMap(cuts: cuts) }
    var grid: WordGrid { WordGrid(words: words, map: map, sourceId: "s") }
    func out(_ i: Int) -> Double { i < 4 ? Double(i) : Double(i) - 2 }

    func propose(_ h: CutawayDrag.Handle, _ orig: ClosedRange<Double>, _ d: Double, before: Double? = nil,
                 after: Double? = nil, targets: [Double] = []) -> CutawayDrag.Proposal? {
        CutawayDrag.propose(handle: h, original: orig, delta: d, grid: grid, before: before, after: after,
                            snapTargets: targets, snapTolerance: 0.3)
    }

    @Test func gridExcludesCutWords() {
        #expect(grid.kept.map(\.index) == [0, 1, 2, 3, 6, 7, 8, 9, 10, 11])
        #expect(grid.nearestStart(to: 3.9)?.index == 6)
        #expect(grid.nearestEnd(to: 3.8)?.index == 3)
    }

    @Test func edgesNeverLandOnCutWords() {
        let kept = Set(grid.kept.map(\.index))
        for step in -100...100 {
            for h in [CutawayDrag.Handle.body, .start, .end] {
                guard let p = propose(h, 2...4.8, Double(step) * 0.1) else { continue }
                #expect(kept.contains(p.startWord) && kept.contains(p.endWord))
            }
        }
    }

    @Test func rangeSpanningACut() throws {
        let p = try #require(propose(.end, 2...3.8, 2))
        #expect(p.startWord == 2 && p.endWord == 7)
        #expect(abs(p.output.upperBound - (out(7) + 0.8)) < 1e-9)
    }

    @Test func roundTripsThroughSoloOutputRange() throws {
        var project = Project(id: "p", title: "p")
        project.cuts = cuts
        let transcript = WordTranscript(engine: "test", source: "s", words: words)
        let base = Cutaway(id: "k1", start: .t(2), end: .t(5), kind: .init(rawValue: "photo"))
        for step in -40...40 {
            for h in [CutawayDrag.Handle.body, .start, .end] {
                guard let p = propose(h, 2...4.8, Double(step) * 0.23) else { continue }
                let c = CutawayDrag.apply(p, to: base)
                let solo = try #require(TimelineBuilder.soloOutputRange(of: c, project: project, words: transcript))
                #expect(abs(solo.lowerBound - p.output.lowerBound) < 1e-9)
                #expect(abs(solo.upperBound - p.output.upperBound) < 1e-9)
            }
        }
    }

    @Test func snapping() throws {
        #expect(TimelineSnap.snap(1.2, to: [1, 5], tolerance: 0.3) == 1)
        #expect(TimelineSnap.snap(1.4, to: [1, 5], tolerance: 0.3) == 1.4)
        let free = try #require(propose(.end, 6...7.8, 0.65))
        let snapped = try #require(propose(.end, 6...7.8, 0.65, targets: [8.7]))
        let pulled = try #require(propose(.end, 6...7.8, 0.35, targets: [7.9]))
        #expect(free.endWord == 10)
        #expect(snapped.endWord == 10)
        #expect(pulled.endWord == 9)  // back to 7.9, then quantized
    }

    @Test func emptyTargetsDisableSnapping() throws {
        let off = try #require(propose(.body, 6...7.8, 0.4))
        let on = try #require(propose(.body, 6...7.8, 0.4, targets: [6.6]))
        #expect(off.startWord == 8)
        #expect(on.startWord == 9)
    }

    @Test func endStopsAtNeighbor() throws {
        let p = try #require(propose(.end, 4...5.8, 4, after: 7))
        #expect(p.output.upperBound <= 7)
        #expect(p.endWord == 8 && p.clamped)
    }

    @Test func startStopsAtNeighbor() throws {
        let p = try #require(propose(.start, 6...7.8, -5, before: 3))
        #expect(p.output.lowerBound >= 3)
        #expect(p.startWord == 3 && p.clamped)
        #expect(p.output.lowerBound == 3)
    }

    @Test func bodyStopsAtNeighbors() throws {
        let right = try #require(propose(.body, 4...5.8, 4, after: 8))
        #expect(right.output.upperBound <= 8 && right.clamped)
        let left = try #require(propose(.body, 6...7.8, -6, before: 4))
        #expect(left.output.lowerBound >= 4 - 1e-9 && left.clamped)
    }

    @Test func existingOverlapIsNotWorsened() throws {
        let p = try #require(propose(.start, 4...6.8, -2, before: 5))
        #expect(p.output.lowerBound >= 4 - 1e-9)
    }

    @Test func nothingFits() {
        #expect(abs((propose(.body, 4...6.8, 0, before: 4, after: 4.2)?.output.upperBound ?? 0) - 6.8) < 1e-9)
        let empty = WordGrid(words: words, map: TimelineMap(cuts: []), sourceId: "s")
        #expect(CutawayDrag.propose(handle: .body, original: 0...1, delta: 0, grid: empty, before: nil, after: nil,
                                    snapTargets: [], snapTolerance: 0) == nil)
        let short = WordGrid(words: [Word(text: "a", start: 0, end: 0.3)],
                             map: TimelineMap(cuts: [Cut(id: "c", source: "s", in: 0, out: 1)]), sourceId: "s")
        #expect(CutawayDrag.propose(handle: .end, original: 0...0.3, delta: 0, grid: short, before: nil, after: nil,
                                    snapTargets: [], snapTolerance: 0, minDuration: 0.5) == nil)
    }

    @Test func minimumTrimClampsAtLastValidWord() throws {
        let short = (0..<10).map { Word(text: "w", start: Double($0) * 0.2, end: Double($0) * 0.2 + 0.18) }
        let g = WordGrid(words: short, map: TimelineMap(cuts: [Cut(id: "c", source: "s", in: 0, out: 2)]), sourceId: "s")
        let end = try #require(CutawayDrag.propose(handle: .end, original: 0...1.98, delta: -5, grid: g, before: nil,
                                                   after: nil, snapTargets: [], snapTolerance: 0, minDuration: 0.5))
        #expect(end.endWord == 2 && end.clamped)
        let start = try #require(CutawayDrag.propose(handle: .start, original: 0...1.98, delta: 5, grid: g, before: nil,
                                                     after: nil, snapTargets: [], snapTolerance: 0, minDuration: 0.5))
        #expect(start.startWord == 7 && start.clamped)
    }

    @Test func videoAssetInDelta() throws {
        let video = Cutaway(id: "v", start: .word(6), end: .word(10), kind: .init(rawValue: "video"),
                            params: ["in": 1.5, "keep": "yes"])
        let right = try #require(propose(.start, 4...8.8, 2))
        #expect(abs(right.assetInDelta - 2) < 1e-9)
        let applied = CutawayDrag.apply(right, to: video)
        #expect(applied.params?["in"]?.doubleValue == 3.5)
        #expect(applied.params?["keep"] == "yes")
        let left = try #require(propose(.start, 4...8.8, -3))
        #expect(CutawayDrag.apply(left, to: video).params?["in"]?.doubleValue == 0)
        let move = try #require(propose(.body, 4...6.8, 2))
        #expect(move.assetInDelta == 0 && CutawayDrag.apply(move, to: video).params == video.params)
        var photo = video
        photo.kind = .init(rawValue: "photo")
        #expect(CutawayDrag.apply(right, to: photo).params == photo.params)
    }

    @Test func viewportZoomKeepsAnchor() {
        let v = TimelineViewport(duration: 60, pixelsPerSecond: 20, origin: 5)
        for factor in [0.01, 0.5, 2.0, 1000.0] {
            let z = v.zoomed(by: factor, around: 17.3)
            #expect(abs(z.x(at: 17.3) - v.x(at: 17.3)) < 1e-6)
            #expect(z.pixelsPerSecond >= TimelineViewport.minPixelsPerSecond && z.pixelsPerSecond <= TimelineViewport.maxPixelsPerSecond)
        }
        let long = TimelineViewport.fitting(duration: 3600, width: 420)
        #expect(abs(long.x(at: 3600) - 420) < 1e-6)
        #expect(v.zoomed(by: 1000, around: 0).pixelsPerSecond / 60 >= 24)
        #expect(v.time(at: -1000) == 0 && v.time(at: 100000) == 60)
        #expect(TimelineViewport.fitting(duration: 50, width: 1000).pixelsPerSecond == 20)
        #expect(TimelineViewport.fitting(duration: 0, width: 0).pixelsPerSecond.isFinite)
    }
}
