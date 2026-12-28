import Foundation
import Testing
@testable import EditDayCore

@Suite struct FrameRateTests {
    private func project(fps: Double = 30) -> Project {
        var p = Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "media/a.mp4", duration: 20, fps: 59.94),
                                                       Source(id: "b", mediaId: "b", path: "media/b.mp4", duration: 20, fps: 25)],
                        cuts: [Cut(id: "c1", source: "a", in: 0.517, out: 4.123), Cut(id: "c2", source: "a", in: 6, out: 10)])
        var card = Cutaway(id: "m", start: .t(0), end: .t(1), kind: .motion, params: .object(["template": .string("text-card")]))
        card.manualRange = 0.7...2.33
        p.cutaways = [card]
        p.format.fps = fps
        return p
    }

    @Test func names() {
        #expect(FrameRate(text: "60") == .fps60 && FrameRate(text: "25 fps") == .fps25 && FrameRate(text: "29.97") == nil && FrameRate(text: "120") == nil)
        for (fps, rate) in [(23.976, FrameRate.fps24), (24, .fps24), (25, .fps25), (29.97, .fps30), (30.02, .fps30), (50, .fps50), (59.94, .fps60)] {
            #expect(FrameRate(footage: fps) == rate, "\(fps)")
        }
        for fps in [0, 12, 27, 120, 240, .nan] { #expect(FrameRate(footage: fps) == nil, "\(fps)") }
    }

    @Test func theFootagesOwn() {
        var p = project()
        #expect(p.footageRate == .fps60)
        p.cuts.append(Cut(id: "c3", source: "b", in: 0, out: 12))
        #expect(p.footageRate == .fps25, "the most on screen")
        p.cuts = []
        #expect(p.footageRate == .fps60)
        p.sources = [Source(id: "s", mediaId: "s", path: "media/slow.mp4", duration: 20, fps: 240)]
        #expect(p.footageRate == nil)
    }

    /// Times are seconds, so nothing is converted and nothing can drift, however often the rate changes.
    @Test func nothingMoves() {
        let old = project()
        var p = old
        let change = p.change(FormatEdit(rate: .fps60), platforms: [])
        #expect(change.rate == .fps60 && change.redrawn == ["m"] && p.format.fps == 60)
        for rate in FrameRate.allCases + [.fps30] {
            p.change(FormatEdit(rate: rate), platforms: [])
            let (a, b) = (TimelineBuilder.build(project: p, words: nil, captions: nil, style: .default), TimelineBuilder.build(project: old, words: nil, captions: nil, style: .default))
            #expect(a.fps == rate.rawValue && a.segments == b.segments && a.duration == b.duration)
        }
        #expect(p == old)
        #expect(p.change(FormatEdit(rate: .fps30), platforms: []) == ShapeChange())
        #expect(p.change(FormatEdit(shape: .square, rate: .fps24), platforms: []).redrawn == ["m"] && p.format == Format(width: 1080, height: 1080, fps: 24))
    }

    /// Splits, trims and moves land on frames of the project's rate, also after hundreds of them.
    @Test(arguments: FrameRate.allCases) func editsAreFrameExact(_ rate: FrameRate) throws {
        var p = project(fps: rate.rawValue)
        p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 9)]
        let grid = FrameGrid(fps: rate.rawValue), total = grid.frame(at: 8)
        func onGrid(_ time: Double) -> Bool { abs(time * grid.fps - (time * grid.fps).rounded()) < 1e-6 }
        var frame = 1, id = "c1", pieces = 1
        while frame < min(total - 4, 200) {
            #expect(try PrecisionPicture.apply(.split(.picture(id), frame), project: &p))
            id = p.cuts[pieces].id
            pieces += 1; frame += pieces % 3 + 1
        }
        let entries = TimelineMap(cuts: p.cuts).entries
        #expect(entries.count == pieces && entries.allSatisfy { onGrid($0.outputStart) && onGrid($0.outputEnd) })
        #expect(abs(entries[pieces - 1].outputEnd - 8) < 1e-9 && zip(p.cuts, p.cuts.dropFirst()).allSatisfy { $0.out == $1.in })
        #expect(try PrecisionPicture.apply(.trim(.picture(id), .end, total - 1), project: &p))
        #expect(abs(TimelineMap(cuts: p.cuts).entries[pieces - 1].outputEnd - grid.seconds(total - 1)) < 1e-9)
        #expect(throws: (any Error).self, "less than a frame") { try PrecisionPicture.apply(.split(.picture(p.cuts[0].id), 1), project: &p) }
    }
}
