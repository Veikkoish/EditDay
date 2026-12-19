import Foundation
import Testing
@testable import EditDayCore

@Suite struct PrecisionOverlayTests {
    private func render(_ p: Project, _ words: WordTranscript? = nil) -> RenderTimeline {
        TimelineBuilder.build(project: p, words: words, captions: [
            CaptionCard(text: "hello world", start: 0, end: 1)
        ], style: .default)
    }

    @Test func layersAndOffsets() throws {
        var p = TimelineBuilderTests.project(cuts: [])
        p.cutaways = [Cutaway(id: "g", start: .t(0), end: .t(2), kind: .video, asset: "clip")]
        try PrecisionOverlay.apply(.split(.graphic("g"), 1), project: &p, timeline: render(p))
        let right = p.cutaways[1].id
        #expect(render(p).cutaways[1].mediaOffset == 1.0 / 30)
        #expect(throws: (any Error).self) {
            try PrecisionOverlay.apply(.moveGraphic(right, startFrame: 0, lane: 0), project: &p, timeline: render(p))
        }
        try PrecisionOverlay.apply(.moveGraphic(right, startFrame: 0, lane: 1), project: &p, timeline: render(p))
        try PrecisionOverlay.apply(.trim(.graphic(right), .start, 1), project: &p, timeline: render(p))
        let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(render(copy).cutaways.map(\.lane) == [0, 1])
        #expect(render(copy).cutaways[1].mediaOffset == 2.0 / 30)
    }

    @Test func videoTracksStackBelowGraphics() throws {
        var p = TimelineBuilderTests.project(cuts: [])
        p.cutaways = [Cutaway(id: "g", start: .t(0), end: .t(2), kind: .video, asset: "g"),
                      Cutaway(id: "v", start: .t(0), end: .t(2), kind: .video, asset: "v")]
        for id in ["g", "v"] { p.cutaways[p.cutaways.firstIndex { $0.id == id }!].manualRange = 0...2 }
        try PrecisionOverlay.apply(.moveGraphic("v", startFrame: 0, lane: -1), project: &p, timeline: render(p))
        // Same time range, different lanes: both survive, the video track is drawn first (underneath).
        #expect(render(p).cutaways.map(\.id) == ["v", "g"])
        #expect(render(p).cutaways.map(\.lane) == [-1, 0])
        #expect(throws: (any Error).self) {
            try PrecisionOverlay.apply(.moveGraphic("v", startFrame: 0, lane: -(Cutaway.maxVideoTracks + 1)),
                                       project: &p, timeline: render(p))
        }
        let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(copy.cutaways.first { $0.id == "v" }?.lane == -1)
    }

    @Test(arguments: [CutawayKind.photo, .video, .motion])
    func graphicsCanMoveAndTrimPastPicture(_ kind: CutawayKind) throws {
        var p = TimelineBuilderTests.project(cuts: [Cut(id: "a", source: "a", in: 0, out: 2)])
        p.cutaways = [Cutaway(id: "g", start: .t(0), end: .t(1), kind: kind, asset: "clip")]
        try PrecisionOverlay.apply(.moveGraphic("g", startFrame: 90, lane: 0), project: &p, timeline: render(p))
        #expect(p.cutaways[0].manualRange == 3...4)
        #expect(render(p).duration == 4)
        try PrecisionOverlay.apply(.trim(.graphic("g"), .end, 150), project: &p, timeline: render(p))
        #expect(p.cutaways[0].manualRange == 3...5)
        #expect(render(p).duration == 5)
    }

    @Test func pictureEndRemainsASnapTarget() {
        #expect(TimelineSnap.snap(2.04, to: [0, 2], tolerance: 0.1) == 2)
        #expect(TimelineSnap.snap(2.3, to: [0, 2], tolerance: 0.1) == 2.3)
        #expect(TimelineSnap.moveStart(1.04, duration: 1, to: [0, 2], tolerance: 0.1) == 1)
    }

    @Test(arguments: [CutawayKind.video, .motion])
    func sourceHandleAndRipple(_ kind: CutawayKind) throws {
        var p = TimelineBuilderTests.project(cuts: [])
        p.cutaways = [Cutaway(id: "g", start: .t(1), end: .t(4), kind: kind, asset: "clip")]
        try PrecisionOverlay.apply(.trim(.graphic("g"), .start, 45), project: &p, timeline: render(p))
        #expect(p.cutaways[0].mediaOffset == 0.5)
        try PrecisionOverlay.apply(.trim(.graphic("g"), .start, 0), project: &p, timeline: render(p))
        #expect(p.cutaways[0].manualRange == 1...4)
        #expect(p.cutaways[0].mediaOffset == 0)
        PrecisionOverlay.ripple(project: &p, removed: 0.5..<1.75, insertedDuration: 0)
        #expect(p.cutaways[0].manualRange == 0.5...2.75)
        #expect(p.cutaways[0].mediaOffset == 0.75)
        PrecisionOverlay.ripple(project: &p, removed: 0..<0.25, insertedDuration: 0)
        #expect(p.cutaways[0].mediaOffset == 0.75)
    }

    @Test func timeOnlyAndManual() throws {
        var p = TimelineBuilderTests.project(cuts: [
            Cut(id: "a", source: "a", in: 0, out: 0.1), Cut(id: "b", source: "a", in: 0.1, out: 2)
        ])
        let id = try #require(render(p).captions.first?.id)
        try PrecisionOverlay.apply(.split(.caption(id), 1), project: &p, timeline: render(p))
        let changed = p.captions.setManualText("left", id: id)
        #expect(changed)
        let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(render(copy).captions.map(\.text) == ["left", "hello world"])
        PrecisionOverlay.ripple(project: &p, removed: 0..<(1.0 / 30), insertedDuration: 0)
        #expect(render(p).captions.map(\.start) == [0])
    }

    @Test func contiguousWord() throws {
        var p = TimelineBuilderTests.project(cuts: [
            Cut(id: "a", source: "a", in: 0, out: 0.1), Cut(id: "b", source: "a", in: 0.1, out: 2)
        ])
        let words = WordTranscript(engine: "test", source: "a", words: [
            Word(text: "hello", start: 0, end: 0.4), Word(text: "world", start: 0.5, end: 1)
        ])
        let timeline = render(p, words)
        let card = try #require(timeline.captions.first)
        #expect(card.start == 0)
        try PrecisionOverlay.apply(.split(.caption(card.id), 15), project: &p, timeline: timeline)
        #expect(render(p, words).captions.map(\.text) == ["hello", "world"])
    }
}
