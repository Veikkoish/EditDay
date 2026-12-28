import Foundation
import Testing
@testable import EditDayCore

@Suite struct ZoomKeyframeTests {
    @Test func interpolationAndBounds() {
        var keys = [ZoomKeyframe(sourceTime: 2, scale: 1, interpolation: .linear),
                    ZoomKeyframe(sourceTime: 6, scale: 3)]
        #expect(ZoomKeyframe.scale(at: 0, keys: keys) == 1)
        #expect(ZoomKeyframe.scale(at: 3, keys: keys) == 1.5)
        #expect(ZoomKeyframe.scale(at: 8, keys: keys) == 3)
        keys[0].interpolation = .smooth
        #expect(ZoomKeyframe.scale(at: 3, keys: keys) == 1.3125)
        keys[0].interpolation = .hold
        #expect(ZoomKeyframe.scale(at: 5, keys: keys) == 1)
        #expect(ZoomKeyframe.scale(at: 6, keys: keys) == 3)
        #expect(ZoomKeyframe.scale(at: 1, keys: []) == 1)
    }

    @Test func invalidAndDuplicateKeys() {
        let keys = [ZoomKeyframe(sourceTime: 1, scale: 2), ZoomKeyframe(sourceTime: .nan, scale: 2),
                    ZoomKeyframe(sourceTime: 1, scale: 3), ZoomKeyframe(sourceTime: 2, scale: 5)]
        #expect(ZoomKeyframe.ordered(keys) == [ZoomKeyframe(sourceTime: 1, scale: 3)])
    }

    @Test func sourceTimeFollowsSpeedAndClipPlacement() throws {
        var cut = Cut(id: "c", source: "s", in: 10, out: 18, outputStart: 5)
        cut.speed = 2
        let entry = try #require(TimelineMap(cuts: [cut]).entries.first)
        let grid = FrameGrid(fps: 30)
        let time = try #require(ZoomKeyframeEditing.sourceTime(frame: 180, entry: entry, grid: grid))
        #expect(time == 12)
        #expect(entry.output(atSource: time) == 6)
        #expect(ZoomKeyframeEditing.sourceTime(frame: 150 + 120, entry: entry, grid: grid) == nil)
        let keys = ZoomKeyframeEditing.setting(2, at: time, keys: [], speed: entry.pace.speed, grid: grid)
        let updated = ZoomKeyframeEditing.setting(3, at: time + 0.001, keys: keys, speed: entry.pace.speed, grid: grid)
        #expect(updated.count == 1)
        #expect(updated.first?.scale == 3)
        #expect(ZoomKeyframeEditing.visible(updated, in: entry).count == 1)
    }

    @Test func oldAndNewCutRoundTrip() throws {
        let old = Data(#"{"id":"c","source":"s","in":0,"out":4,"future":true}"#.utf8)
        var cut = try JSONDecoder().decode(Cut.self, from: old)
        #expect(cut.zoomKeyframes == nil)
        #expect(try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(cut)) == cut)
        cut.zoomKeyframes = [ZoomKeyframe(sourceTime: 1, scale: 1), ZoomKeyframe(sourceTime: 3, scale: 2)]
        #expect(try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(cut)) == cut)
        #expect(cut.extras["future"] == .bool(true))
    }
    @Test func splitPreservesKeysAndTransferRejectsLoss() throws {
        var project = Project(id: "p", title: "p", sources: [
            Source(id: "s", mediaId: "s", path: "s.mov", duration: 12, hasAudio: true)
        ])
        let keys = [ZoomKeyframe(sourceTime: 1, scale: 1), ZoomKeyframe(sourceTime: 5, scale: 2)]
        var cut = Cut(id: "a", source: "s", in: 1, out: 5)
        cut.zoomKeyframes = keys
        project.cuts = [cut, Cut(id: "b", source: "s", in: 6, out: 9)]
        let before = TimelineBuilder.build(project: project, words: nil, captions: nil, style: .default)
        #expect(throws: (any Error).self) {
            try PrecisionPicture.toVideo("a", frame: 0, lane: -1, project: &project, timeline: before)
        }
        _ = try PrecisionPicture.apply(.split(.picture("a"), 60), project: &project)
        #expect(project.cuts[0].zoomKeyframes == keys)
        #expect(project.cuts[1].zoomKeyframes == keys)
        let timeline = TimelineBuilder.build(project: project, words: nil, captions: nil, style: .default)
        #expect(timeline.segments[1].zoomKeyframes == keys)
    }

}

@Suite struct KeyframeMoveTests {
    private let grid = FrameGrid(fps: 30)

    @Test func zoomKeyMovesAndClampsToClip() throws {
        let cut = Cut(id: "c", source: "s", in: 10, out: 18, outputStart: 5)
        let entry = try #require(TimelineMap(cuts: [cut]).entries.first)
        let keys = [ZoomKeyframe(sourceTime: 12, scale: 2), ZoomKeyframe(sourceTime: 16, scale: 3)]
        let moved = ZoomKeyframeEditing.moving(from: 12, toOutput: 8, keys: keys, entry: entry, grid: grid)
        #expect(moved.map(\.sourceTime) == [13, 16])
        #expect(moved.first?.scale == 2)
        let clamped = ZoomKeyframeEditing.moving(from: 16, toOutput: 99, keys: keys, entry: entry, grid: grid)
        #expect(try #require(clamped.last).sourceTime < 18)
        let early = ZoomKeyframeEditing.moving(from: 12, toOutput: 0, keys: keys, entry: entry, grid: grid)
        #expect(early.first?.sourceTime == 10)
        // onto another key, or a missing key: unchanged
        #expect(ZoomKeyframeEditing.moving(from: 12, toOutput: 11, keys: keys, entry: entry, grid: grid) == keys)
        #expect(ZoomKeyframeEditing.moving(from: 99, toOutput: 8, keys: keys, entry: entry, grid: grid) == keys)
    }

    @Test func overlayKeyMapsThroughTrimOffset() {
        let editing = OverlayKeyframeEditing(start: 4, end: 8, offset: 1, grid: grid)
        let keys = [OverlayKeyframe(time: 2, transform: OverlayTransform()), OverlayKeyframe(time: 4, transform: OverlayTransform())]
        let moved = editing.moving(from: 2, toOutput: 6, keys: keys)
        #expect(moved.map(\.time) == [3, 4])
        #expect(editing.moving(from: 2, toOutput: 7, keys: keys) == keys)  // lands on the key at local 4
        #expect(editing.moving(from: 2, toOutput: 0, keys: keys).first?.time == 1)
    }
}
