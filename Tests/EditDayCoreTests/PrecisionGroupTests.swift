import Foundation
import Testing
@testable import EditDayCore

@Suite struct PrecisionGroupTests {
    private static let cards = [
        CaptionCard(text: "one", start: 0.2, end: 1),
        CaptionCard(text: "two", start: 2.2, end: 3),
        CaptionCard(text: "three", start: 4.2, end: 5),
    ]

    private func render(_ p: Project) -> RenderTimeline {
        TimelineBuilder.build(project: p, words: nil, captions: Self.cards, style: .default)
    }

    /// Three 2 s pictures (a b c), three cards (one per picture), graphics g (lane 0, in b) and h (lane 1, in c).
    private func fixture() -> Project {
        var p = TimelineBuilderTests.project(cuts: [
            Cut(id: "a", source: "a", in: 0, out: 2), Cut(id: "b", source: "a", in: 2, out: 4),
            Cut(id: "c", source: "a", in: 4, out: 6),
        ])
        var g = Cutaway(id: "g", start: .t(2.5), end: .t(3.5), kind: .video, asset: "clip")
        g.manualRange = 2.5...3.5
        var h = Cutaway(id: "h", start: .t(4.5), end: .t(5.5), kind: .video, asset: "clip")
        h.manualRange = 4.5...5.5
        h.lane = 1
        p.cutaways = [g, h]
        return p
    }

    @Test func groupDeleteAcrossLanes() throws {
        var p = fixture()
        let timeline = render(p)
        let two = try #require(timeline.captions.first { $0.text == "two" }?.id)
        // Picture a + graphic h + caption "two": mixed lanes, one mutation.
        let applied = try PrecisionGroup.apply(
            .deleteMany([.picture("a"), .graphic("h"), .caption(two)]), project: &p, timeline: timeline)
        #expect(applied)
        #expect(p.cuts.map(\.id) == ["b", "c"])
        #expect(p.cutaways.map(\.id) == ["g"])
        // a was 2 s long, so g slides from 2.5 to 0.5.
        #expect(p.cutaways[0].manualRange == 0.5...1.5)
        let after = render(p)
        #expect(after.duration == 4)
        #expect(after.captions.map(\.text) == ["three"])
        #expect(after.captions[0].start == 2.2)
        #expect(Set(p.captions.suppressed).count == p.captions.suppressed.count)
    }

    @Test func overlappingSelectionRipplesOnce() throws {
        var p = fixture()
        // Adjacent pictures plus a graphic that lies inside one of them.
        _ = try PrecisionGroup.apply(.deleteMany([.picture("a"), .picture("b"), .graphic("g")]),
                                 project: &p, timeline: render(p))
        #expect(p.cuts.map(\.id) == ["c"])
        #expect(p.cutaways.map(\.id) == ["h"])
        #expect(p.cutaways[0].manualRange == 0.5...1.5)
        #expect(render(p).duration == 2)
        // Picture-only selection in the middle keeps both neighbours in place.
        var q = fixture()
        _ = try PrecisionGroup.apply(.deleteMany([.picture("c")]), project: &q, timeline: render(q))
        #expect(q.cuts.map(\.id) == ["a", "b"])
    }

    @Test func invalidSelectionsChangeNothing() throws {
        let p = fixture()
        let timeline = render(p)
        for targets: Set<PrecisionTarget> in [
            [], [.picture("a"), .graphic("nope")],
            [.picture("a"), .caption("caption-99")], [.picture("zzz")],
        ] {
            var copy = p
            #expect(throws: (any Error).self) {
                _ = try PrecisionGroup.apply(.deleteMany(targets), project: &copy, timeline: timeline)
            }
            #expect(copy == p)
        }
    }

    @Test func deletingEveryPictureClearsTheTimelineAndStaysCleared() throws {
        var p = fixture()
        _ = try PrecisionGroup.apply(.deleteMany([.picture("a"), .picture("b"), .picture("c")]), project: &p, timeline: render(p))
        #expect(p.cuts.isEmpty && p.timelineCleared == true)
        // An empty cut list normally means "the whole talent source"; a cleared timeline must stay empty.
        #expect(TimelineBuilder.effectiveCuts(p).isEmpty)
        #expect(TimelineMap(cuts: TimelineBuilder.effectiveCuts(p)).duration == 0)
    }

    @Test func duplicatePlacement() throws {
        var p = TimelineBuilderTests.project(cuts: [Cut(id: "a", source: "a", in: 0, out: 6)])
        var g = Cutaway(id: "g", start: .t(0), end: .t(1), kind: .video, asset: "clip")
        g.manualRange = 0...1
        p.cutaways = [g]
        // Free spot right after the original on the same lane.
        _ = try PrecisionGroup.apply(.duplicateGraphic("g", startFrame: 30), project: &p, timeline: render(p))
        #expect(p.cutaways.count == 2)
        let copy = p.cutaways[1]
        #expect(copy.id != "g" && copy.lane == 0 && copy.manualRange == 1...2 && copy.asset == "clip")
        // Occupied there: the other lane at the same time.
        _ = try PrecisionGroup.apply(.duplicateGraphic("g", startFrame: 30), project: &p, timeline: render(p))
        #expect(p.cutaways[1].lane == 1 && p.cutaways[1].manualRange == 1...2)
        // Both lanes occupied at 1 s: first free gap later on the original lane.
        _ = try PrecisionGroup.apply(.duplicateGraphic("g", startFrame: 30), project: &p, timeline: render(p))
        #expect(p.cutaways[1].lane == 0 && p.cutaways[1].manualRange == 2...3)
        #expect(Set(p.cutaways.map(\.id)).count == 4)
        // Copies can extend past the picture end.
        var full = p
        _ = try PrecisionGroup.apply(.duplicateGraphic("g", startFrame: 180), project: &full, timeline: render(full))
        #expect(full.cutaways[1].manualRange == 6...7)
        #expect(render(full).duration == 7)
        let copied = full
        #expect(throws: (any Error).self) {
            _ = try PrecisionGroup.apply(.duplicateGraphic("nope", startFrame: 0), project: &full, timeline: render(full))
        }
        #expect(full == copied)
    }
}
