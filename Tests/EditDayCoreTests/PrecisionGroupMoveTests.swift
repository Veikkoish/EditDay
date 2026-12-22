import Foundation
import Testing
@testable import EditDayCore

@Suite struct PrecisionGroupMoveTests {
    private func render(_ p: Project) -> RenderTimeline {
        TimelineBuilder.build(project: p, words: nil, captions: [
            CaptionCard(text: "one", start: 0.2, end: 1), CaptionCard(text: "three", start: 4.2, end: 5),
        ], style: .default)
    }

    /// Three 2 s pictures (a b c), graphics g (in b) and h (in c) on one lane, one music track.
    private func fixture() -> (Project, UUID) {
        var p = TimelineBuilderTests.project(cuts: [
            Cut(id: "a", source: "a", in: 0, out: 2), Cut(id: "b", source: "a", in: 2, out: 4),
            Cut(id: "c", source: "a", in: 4, out: 6),
        ])
        p.cutaways = [("g", 2.5...3.5), ("h", 4.5...5.5)].map { id, range in
            var item = Cutaway(id: id, start: .t(range.lowerBound), end: .t(range.upperBound), kind: .video, asset: "clip")
            item.manualRange = range
            return item
        }
        let music = ProjectAudioTrack(id: UUID(), name: "music", asset: "m.wav", referenceSource: nil, offset: 1)
        p.audioMix = ProjectAudio()
        p.audioMix?.tracks = [music]
        return (p, music.id)
    }

    @Test func adjacentPicturesMoveTogether() throws {
        var (p, _) = fixture()
        let applied = try PrecisionGroup.apply(.moveMany([.picture("b"), .picture("c")], by: 1),
                                               project: &p, timeline: render(p))
        #expect(applied)
        #expect(p.cuts.map(\.id) == ["a", "b", "c"])
        #expect(p.cuts.map(\.outputStart) == [0, 3, 5])
        // Items outside the selection stay where they were.
        #expect(p.cutaways.map(\.manualRange) == [2.5...3.5, 4.5...5.5])
        #expect(p.audioMix?.tracks[0].offset == 1)
    }

    @Test func everyLaneMovesByTheSameTime() throws {
        var (p, music) = fixture()
        let before = render(p)
        let card = try #require(before.captions.first { $0.text == "three" })
        _ = try PrecisionGroup.apply(
            .moveMany([.picture("c"), .graphic("g"), .graphic("h"), .caption(card.id), .audio(music)], by: 1),
            project: &p, timeline: before)
        #expect(p.cuts.map(\.outputStart) == [0, 2, 5])
        #expect(p.cutaways.map(\.manualRange) == [3.5...4.5, 5.5...6.5])
        #expect(p.audioMix?.tracks[0].offset == 2)
        let after = render(p)
        #expect(after.captions.map(\.text) == ["one", "three"])
        let moved = try #require(after.captions.first { $0.id == card.id })
        #expect(abs(moved.start - card.start - 1) < 1e-9 && abs(moved.end - card.end - 1) < 1e-9)
        #expect(after.captions.first { $0.text == "one" }?.start == before.captions.first { $0.text == "one" }?.start)
    }

    @Test func captionsMoveWithoutAPicture() throws {
        var (p, _) = fixture()
        let before = render(p)
        let card = try #require(before.captions.first { $0.text == "three" })
        _ = try PrecisionGroup.apply(.moveMany([.caption(card.id), .graphic("h")], by: 1), project: &p, timeline: before)
        let after = render(p)
        #expect(after.captions.map(\.text) == ["one", "three"])
        #expect(after.captions.contains { $0.id == card.id && abs($0.start - card.start - 1) < 1e-9 })
        #expect(p.cutaways[1].manualRange == 5.5...6.5)
    }

    @Test func movesThatDoNotFitChangeNothing() throws {
        let (p, _) = fixture()
        for edit: PrecisionEdit in [
            .moveMany([.graphic("h"), .picture("b")], by: 1),       // b would cover c
            .moveMany([.picture("c"), .graphic("g")], by: 1.5),     // g would cover h
            .moveMany([.picture("a"), .graphic("g")], by: -1),      // before 0
            .moveMany([.picture("c"), .graphic("nope")], by: 1),
            .moveMany([], by: 1),
        ] {
            var copy = p
            #expect(throws: (any Error).self) { try PrecisionGroup.apply(edit, project: &copy, timeline: render(p)) }
            #expect(copy == p)
        }
    }

    @Test func leftDragStopsWhenTheFirstItemReachesZero() {
        #expect(PrecisionGroup.clampedMove(-3, starts: [2, 1]) == -1)
        #expect(PrecisionGroup.clampedMove(-0.5, starts: [2, 1]) == -0.5)
        #expect(PrecisionGroup.clampedMove(4, starts: [2, 1]) == 4)
    }
}
