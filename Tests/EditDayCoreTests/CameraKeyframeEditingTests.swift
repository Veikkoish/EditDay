import Foundation
import Testing
@testable import EditDayCore

@Suite struct CameraKeyframeEditingTests {
    /// Output 10–14 s of an overlay whose first 2 s were trimmed away.
    private let editing = CameraKeyframeEditing(clip: OverlayKeyframeEditing(start: 10, end: 14, offset: 2, grid: FrameGrid(fps: 30)))
    private let a = CameraView(x: 0.2, zoom: 2), b = CameraView(x: 0.8, zoom: 3)

    @Test func firstChangeIsOneStaticViewAtTheClipStart() {
        let keys = editing.looking(at: a, time: 3.5, keys: [])
        #expect(keys == [CameraKeyframe(time: 2, view: a)])
        // Still static: changed in place wherever the playhead is, even off the clip.
        #expect(editing.looking(at: b, time: 3.5, keys: keys) == [CameraKeyframe(time: 2, view: b)])
        #expect(editing.looking(at: b, time: nil, keys: keys) == [CameraKeyframe(time: 2, view: b)])
    }

    @Test func aMoveIsEditedAtThePlayhead() {
        let keys = [CameraKeyframe(time: 2, view: a, interpolation: .linear), CameraKeyframe(time: 5, view: b)]
        let c = CameraView(x: 0.5, zoom: 6)
        let updated = editing.looking(at: c, time: 2.01, keys: keys)
        #expect(updated == [CameraKeyframe(time: 2, view: c, interpolation: .linear), keys[1]])
        #expect(editing.looking(at: c, time: 3, keys: keys).map(\.time) == [2, 3, 5])
        #expect(editing.looking(at: c, time: nil, keys: keys) == keys)
        #expect(editing.looking(at: CameraView(zoom: 0), time: 3, keys: keys) == keys)
    }

    @Test func aStopIsAddedToAStaticView() {
        let keys = editing.addingStop(a, at: 4, keys: [CameraKeyframe(time: 2, view: a)])
        #expect(keys.map(\.time) == [2, 4])
    }

    @Test func aHeldStopIsChangedAsOne() throws {
        let keys = CameraPreset.tabletop.keys(over: try #require(editing.visibleRange))
        let before = CameraKeyframeEditing.stops(keys)
        for time in [before[1].time, before[1].time + before[1].hold / 2] {
            let after = CameraKeyframeEditing.stops(editing.looking(at: a, time: time, keys: keys))
            #expect(after.count == 3 && after[1].view == a && after[1].time == before[1].time && after[1].hold == before[1].hold)
            #expect(after[0] == before[0] && after[2] == before[2])
        }
        #expect(editing.stop(at: before[1].time - 0.2, keys: keys) == nil)
        #expect(editing.stop(at: before[1].time, keys: keys) == 2...3)
    }

    @Test func aStopJustAddedCanBeMovedAwayFromTheViewBeforeIt() {
        let two = editing.addingStop(a, at: 4, keys: editing.looking(at: a, time: 2, keys: []))
        #expect(editing.looking(at: b, time: 4, keys: two).map(\.view) == [a, b])
    }

    @Test func presetRangeKeepsTheLastStopVisible() throws {
        let range = try #require(editing.visibleRange)
        let keys = CameraPreset.pushIn.keys(over: range)
        #expect(keys.count == 2 && editing.visible(keys) == keys)
        #expect(editing.outputTime(range.lowerBound) == 10)
        let short = CameraKeyframeEditing(clip: OverlayKeyframeEditing(start: 0, end: 1.0 / 30, offset: 0, grid: FrameGrid(fps: 30)))
        #expect(short.visibleRange == nil)
    }

    @Test func keysMoveByFramesInsideTheClipAndNotOntoEachOther() {
        let keys = [CameraKeyframe(time: 2, view: a), CameraKeyframe(time: 4, view: b, interpolation: .hold)]
        let moved = editing.moving(from: 4, toOutput: 13, keys: keys)
        #expect(moved.count == 2 && abs(moved[1].time - 5) < 1e-9 && moved[1].view == b && moved[1].interpolation == .hold)
        #expect(editing.moving(from: 4, toOutput: 10, keys: keys) == keys)
        #expect(editing.moving(from: 4, toOutput: 99, keys: keys)[1].time < 6)
        #expect(editing.moving(from: 3, toOutput: 11, keys: keys) == keys)
    }

    @Test func holdsAreOneStop() {
        let stops = [CameraStop(time: 0, hold: 1, view: a), CameraStop(time: 3, view: b)]
        #expect(CameraKeyframeEditing.stops(CameraPath.keys(stops: stops)) == stops)
    }

    @Test func newMarksSitInTheMiddleOfTheViewAndStayOnThePicture() {
        // 2:1 picture in a 1:2 frame at zoom 1: a quarter of the width shows.
        let view = CameraView(x: 0.5, y: 0.5)
        let circle = PictureHighlight.centered(.ellipse, in: view, pictureAspect: 2, frameAspect: 0.5)
        #expect(circle == NormalizedRect(x: 0.4375, y: 0.375, width: 0.125, height: 0.25))
        #expect(PictureHighlight.centered(.underline, in: view, pictureAspect: 2, frameAspect: 0.5).height < 0.06)
        let corner = PictureHighlight(id: "m", rect: PictureHighlight.centered(.box, in: CameraView(x: 0, y: 1), pictureAspect: 2, frameAspect: 0.5))
        #expect(corner.rect.x == 0 && corner.rect.maxY == 1 && corner.isValid)
        #expect(corner.moved(dx: 5, dy: 0).rect.maxX == 1)
        #expect(corner.resized(dx: -5, dy: 5).rect.width == PictureHighlight.minSide && corner.resized(dx: -5, dy: 5).rect.maxY <= 1)
    }
}
