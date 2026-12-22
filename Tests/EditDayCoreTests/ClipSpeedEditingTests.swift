import Foundation
import Testing
@testable import EditDayCore

@Suite struct ClipSpeedEditingTests {
    /// Two 4 s clips, with overlays on the first, at the join and on the second.
    private func project(placed: Bool = false) -> Project {
        var p = TimelineBuilderTests.project(cuts: [Cut(id: "a", source: "a", in: 0, out: 4), Cut(id: "b", source: "a", in: 4, out: 8)])
        if placed { p.cuts[0].outputStart = 0; p.cuts[1].outputStart = 5 }
        return p
    }

    private func overlay(_ id: String, _ range: ClosedRange<Double>, lane: Int = 0) -> Cutaway {
        var c = Cutaway(id: id, start: .t(range.lowerBound), end: .t(range.upperBound), kind: .video, asset: id + ".mov")
        c.manualRange = range
        c.lane = lane
        return c
    }

    @Test func laterClipsKeepTheirGapInsteadOfLeavingAHole() {
        var p = project(placed: true)
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["a"], project: &p) == 1)
        // 4 s became 2 s; the 1 s gap after it is still 1 s.
        #expect(p.cuts.map(\.outputStart) == [0, 3])
        #expect(ClipSpeedEditing.setSpeed(0.5, ids: ["a"], project: &p) == 1)
        #expect(p.cuts.map(\.outputStart) == [0, 9])
    }

    @Test func overlaysAndCaptionsStayWithTheirFootage() {
        var p = project()
        p.cutaways = [overlay("on", 2...3), overlay("next", 3...3.5), overlay("other", 2...4, lane: 1), overlay("late", 5...6)]
        p.captions.manual = [.init(text: "hi", start: 2, end: 3), .init(text: "yo", start: 6, end: 7)]
        p.captions.manual[0].tokens = [.init(text: "hi", start: 2)]
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["a"], project: &p) == 1)
        // "on" is cut short by the overlay after it on the same track; the others keep their length.
        #expect(p.cutaways.map(\.manualRange) == [1...1.5, 1.5...2, 1...3, 3...4])
        #expect(p.captions.manual.map(\.start) == [1, 4] && p.captions.manual.map(\.end) == [1.5, 5])
        #expect(p.captions.manual[0].tokens?.first?.start == 1)
    }

    @Test func aRecordingWithoutCutsBecomesOneClip() {
        var p = project()
        p.cuts = []
        let whole = TimelineBuilder.effectiveCuts(p)
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["c1"], project: &p) == 1)
        #expect(p.cuts.map(\.id) == ["c1"] && p.cuts[0].out == whole[0].out && p.cuts[0].speed == 2)
    }

    @Test func unknownClipsChangeNothingAndNormalSpeedIsNotStored() {
        var p = project()
        let before = p
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["zzz"], project: &p) == 0)
        #expect(p == before)
        #expect(ClipSpeedEditing.setSpeed(1, ids: ["a", "b"], project: &p) == 2)
        #expect(p.cuts == before.cuts)
    }

    @Test func timeAnchorsFollowASpedUpClip() {
        var p = project()
        p.cuts[0].speed = 2
        p.cutaways = [Cutaway(id: "k", start: .t(2), end: .t(3), kind: .photo, asset: "k.png")]
        #expect(TimelineBuilder.soloOutputRange(of: p.cutaways[0], project: p, words: nil) == 1...1.5)
        let timeline = TimelineBuilder.build(project: p, words: nil, captions: nil, style: CaptionStyle())
        #expect(timeline.cutaways.map(\.outputStart) == [1] && timeline.cutaways.map(\.outputEnd) == [1.5])
    }
}
