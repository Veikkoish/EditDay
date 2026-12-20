import Foundation
import Testing
@testable import EditDayCore

@Suite struct OverlayKeyframeTests {
    @Test func sharedCurveInterpolatesEveryTransformProperty() {
        var keys = [
            OverlayKeyframe(time: 0, transform: .init(x: 0, y: -1, scale: 1, opacity: 0), interpolation: .linear),
            OverlayKeyframe(time: 2, transform: .init(x: 1, y: 1, scale: 3, opacity: 1))
        ]
        #expect(OverlayKeyframe.value(at: 1, keys: keys) == OverlayTransform(x: 0.5, y: 0, scale: 2, opacity: 0.5))
        keys[0].interpolation = .hold
        #expect(OverlayKeyframe.value(at: 1, keys: keys) == keys[0].transform)
        #expect(OverlayKeyframe.value(at: 2, keys: keys) == keys[1].transform)
        #expect(OverlayKeyframe.value(at: 1, keys: [], fallback: .init(x: 1)).x == 1)
    }

    @Test func trimmedAndMovedOverlayKeepsOriginalKeyTimes() throws {
        let keys = [OverlayKeyframe(time: 0, transform: .init()),
                    OverlayKeyframe(time: 3, transform: .init(x: 1))]
        let editing = OverlayKeyframeEditing(start: 10, end: 12, offset: 2, grid: FrameGrid(fps: 30))
        #expect(editing.localTime(frame: 330) == 3)
        #expect(editing.localTime(frame: 360) == nil)
        #expect(editing.visible(keys) == [keys[1]])
        #expect(editing.outputTime(keys[1]) == 11)
        let updated = editing.setting(.init(x: 0.5), at: 3, keys: keys)
        #expect(updated.count == 2 && updated[1].transform.x == 0.5)
    }

    @Test func oldAndAnimatedCutawaysRoundTrip() throws {
        let old = Data(#"{"id":"g","start":{"t":0},"end":{"t":2},"placement":"full","kind":"photo","asset":"a.png"}"#.utf8)
        var clip = try JSONDecoder().decode(Cutaway.self, from: old)
        #expect(clip.transformKeyframes == nil)
        clip.transformKeyframes = [.init(time: 0, transform: .init()), .init(time: 1, transform: .init(opacity: 0.5))]
        #expect(try JSONDecoder().decode(Cutaway.self, from: JSONEncoder().encode(clip)) == clip)
    }
}
