import Foundation
import Testing
@testable import EditDayCore

@Suite struct IndependentTimelineTests {
    private func fixture() -> Project {
        var p = Project(id: "p", title: "p", sources: [
            Source(id: "a", mediaId: "a", path: "a.mov", duration: 12, hasAudio: true)
        ])
        p.cuts = [Cut(id: "a1", source: "a", in: 1, out: 4),
                  Cut(id: "a2", source: "a", in: 5, out: 8)]
        p.cutaways = [Cutaway(id: "g", start: .t(1), end: .t(2), kind: .video, asset: "a.mov")]
        return p
    }

    private func render(_ p: Project) -> RenderTimeline {
        TimelineBuilder.build(project: p, words: nil,
            captions: [CaptionCard(text: "hello", start: 1.2, end: 2)], style: .default)
    }

    @Test func trimsLeaveOtherTracksAndGapsInPlace() throws {
        var p = fixture()
        let before = render(p)
        _ = try PrecisionPicture.apply(.trim(.picture("a1"), .end, 60), project: &p, timeline: before)
        var map = TimelineMap(cuts: p.cuts, minimumDuration: p.timelineEnd ?? 0)
        #expect(map.entries.map(\.outputStart) == [0, 3])
        #expect(map.entries[0].outputEnd == 2 && map.duration == 6)
        #expect(map.sourceTime(forOutput: 2.5) == nil)
        #expect(render(p).captions.map(\.text) == before.captions.map(\.text))
        #expect(render(p).captions.map(\.start) == before.captions.map(\.start))
        #expect(render(p).cutaways.map(\.outputStart) == before.cutaways.map(\.outputStart))
        _ = try PrecisionPicture.apply(.trim(.picture("a1"), .end, 90), project: &p, timeline: render(p))
        _ = try PrecisionPicture.apply(.trim(.picture("a2"), .start, 105), project: &p, timeline: render(p))
        map = TimelineMap(cuts: p.cuts, minimumDuration: p.timelineEnd ?? 0)
        #expect(map.entries[0].outputEnd == 3 && map.entries[1].outputStart == 3.5)
        #expect(map.duration == 6)
        _ = try PrecisionPicture.apply(.trim(.picture("a2"), .end, 150), project: &p, timeline: render(p))
        // The trailing empty space is no longer part of the rendered sequence.
        #expect(render(p).duration == 5)
        let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(copy == p)
        #expect(render(copy).duration == 5)
    }

    @Test func transfersPreserveTimingAndRejectCollisions() throws {
        var p = fixture()
        try PrecisionPicture.toVideo("a1", frame: 0, lane: -1, project: &p, timeline: render(p))
        #expect(p.cuts.map(\.id) == ["a2"])
        let video = try #require(p.cutaways.first { $0.lane == -1 })
        #expect(video.manualRange == 0...3 && video.params?["in"]?.doubleValue == 1)
        let source = try #require(p.sources.first)
        var animated = p
        animated.cutaways[animated.cutaways.count - 1].animateOut = OverlayAnimation(.unknown("swirl"))
        #expect(throws: PrecisionPicture.Failure.self, "V1 has no in and out animations, so none is dropped silently") {
            try PrecisionPicture.fromVideo(video.id, frame: 30, source: source, project: &animated, timeline: render(animated))
        }
        try PrecisionPicture.fromVideo(video.id, frame: 30, source: source, project: &p, timeline: render(p))
        let map = TimelineMap(cuts: p.cuts)
        #expect(map.entries.map(\.outputStart) == [1, 4])
        #expect(map.entries[0].sourceIn == 1)
        #expect(p.cuts.first?.includeAudio == true)
        #expect(!p.cutaways.contains { $0.id == video.id })
        #expect(throws: (any Error).self) {
            try PrecisionPicture.move("a2", frame: 30, project: &p, timeline: render(p))
        }
    }

    @Test func videoOverSpedUpPictureKeepsTheRestInSync() throws {
        var p = fixture()
        p.cuts = [Cut(id: "fast", source: "a", in: 0, out: 8)]
        p.cuts[0].speed = 2
        let source = try #require(p.sources.first)
        try PrecisionPicture.fromVideo("g", frame: 30, source: source, project: &p, timeline: render(p))
        let map = TimelineMap(cuts: p.cuts)
        // The overlay covers one second of footage, half a second on the timeline.
        #expect(map.entries.map(\.outputStart) == [0, 1, 1.5])
        #expect(map.entries.map(\.sourceIn) == [0, 0, 3])
        #expect(map.entries.map(\.sourceOut) == [2, 0.5, 8])
        #expect(map.duration == 4)
    }

    @Test func movesThatWouldLoseSettingsAreRefused() throws {
        var p = fixture()
        p.cuts[0].speed = 2
        let fast = p
        #expect(throws: (any Error).self) {
            try PrecisionPicture.toVideo("a1", frame: 0, lane: -1, project: &p, timeline: render(p))
        }
        #expect(p == fast)
        let source = try #require(p.sources.first)
        let settings: [(inout Cutaway) -> Void] = [
            { $0.camera = [CameraKeyframe(time: 0, view: CameraView(zoom: 2))] },
            { $0.transformKeyframes = [OverlayKeyframe(time: 0, transform: .init(x: 0.2))] },
        ]
        for set in settings {
            var q = fixture()
            set(&q.cutaways[0])
            #expect(throws: (any Error).self) {
                try PrecisionPicture.fromVideo("g", frame: 0, source: source, project: &q, timeline: render(q))
            }
        }
    }

    @Test func mutedVideoKeepsItsAudioSettingOnV1() throws {
        var p = fixture()
        p.cutaways[0].includeAudio = false
        let source = try #require(p.sources.first)
        try PrecisionPicture.fromVideo("g", frame: 0, source: source, project: &p, timeline: render(p))
        #expect(p.cuts.first?.includeAudio == false)
        let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(render(copy).segments.first?.includeAudio == false)
    }

    @Test func snappingIsOptionalAndPreservesDuration() {
        #expect(TimelineSnap.snap(2.08, to: [2, 4], tolerance: 0.1) == 2)
        #expect(TimelineSnap.snap(2.08, to: [], tolerance: 0.1) == 2.08)
        #expect(abs(TimelineSnap.moveStart(2.08, duration: 1, to: [3], tolerance: 0.1) - 2) < 1e-9)
        #expect(TimelineSnap.moveStart(2.08, duration: 1, to: [], tolerance: 0.1) == 2.08)
        #expect(TimelineSnap.moveStart(2.08, duration: 1, to: [2, 3.08], tolerance: 0.1) == 2.08)
        #expect(EditorLayout.equalTrackHeight(available: 100, count: 10) == 24)
        #expect(EditorLayout.equalTrackHeight(available: 200, count: 4) == 41.25)
    }

    @Test func insertionPreservesTrailingBlank() throws {
        var p = fixture()
        p.timelineEnd = 10
        let source = Source(id: "b", mediaId: "b", path: "b.mov", duration: 2)
        try PrecisionPicture.insert(source, into: &p, at: 8)
        #expect(p.timelineEnd == 12)
        #expect(TimelineMap(cuts: p.cuts).entries.last?.outputStart == 8)
    }
}

@Suite struct ShortCutawayTests {
    /// Feedback 2026-12-18 #11: intentionally short cutaways are legitimate; only an empty range is dropped.
    @Test func quarterSecondCutawayIsKeptWithoutNote() {
        var p = Project(id: "p", title: "p", sources: [
            Source(id: "a", mediaId: "a", path: "a.mov", duration: 12, hasAudio: true)
        ])
        p.cuts = [Cut(id: "a1", source: "a", in: 0, out: 8)]
        p.cutaways = [Cutaway(id: "c3", start: .t(2), end: .t(2.25), kind: .video, asset: "b.mov")]
        let timeline = TimelineBuilder.build(project: p, words: nil, captions: [], style: .default)
        #expect(timeline.cutaways.map(\.id) == ["c3"])
        #expect(abs((timeline.cutaways.first.map { $0.outputEnd - $0.outputStart } ?? 0) - 0.25) < 1e-6)
    }
}
