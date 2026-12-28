import Foundation
import Testing
@testable import EditDayCore

@Suite struct CameraPathTests {
    @Test func zoomMixesGeometricallyAndHoldsOutsideTheKeys() {
        let keys = [CameraKeyframe(time: 1, view: .init(x: 0.2, zoom: 1), interpolation: .linear),
                    CameraKeyframe(time: 3, view: .init(x: 0.6, zoom: 4, rotation: 2))]
        let middle = CameraKeyframe.value(at: 2, keys: keys)
        #expect(abs((middle?.zoom ?? 0) - 2) < 1e-9 && abs((middle?.x ?? 0) - 0.4) < 1e-9 && middle?.rotation == 1)
        #expect(CameraKeyframe.value(at: 0, keys: keys) == keys[0].view)
        #expect(CameraKeyframe.value(at: 9, keys: keys) == keys[1].view)
        #expect(CameraKeyframe.value(at: 1, keys: []) == nil)
    }

    @Test func viewsStayInsideThePicture() {
        // A square picture in a 9:16 frame: 56.25 % of its width shows at zoom 1.
        let view = CameraView(x: 0, y: 1, zoom: 1).clamped(pictureAspect: 1, frameAspect: 9.0 / 16)
        #expect(abs(view.x - 0.28125) < 1e-9 && view.y == 0.5)
        #expect(CameraView(x: 0.1, zoom: 0.4).clamped(pictureAspect: 1, frameAspect: 9.0 / 16).x == 0.5)
        #expect(CameraView(x: 0.4, y: 0.6, zoom: 8).clamped(pictureAspect: 1, frameAspect: 0.5625) == CameraView(x: 0.4, y: 0.6, zoom: 8))
    }

    @Test func stopsRestAndLeaveRoomToMove() {
        let a = CameraView(x: 0.2, zoom: 3), b = CameraView(x: 0.8, zoom: 3)
        let keys = CameraPath.keys(stops: [CameraStop(time: 2, view: b), CameraStop(time: 0, hold: 5, view: a)])
        #expect(keys.map(\.time) == [0, 1.6, 2])
        #expect(keys.map(\.view) == [a, a, b])
        #expect(CameraPath.maxZoom(keys) == 3)
    }

    @Test func everyPresetFillsItsRangeWithValidKeys() {
        for preset in CameraPreset.allCases {
            let keys = preset.keys(over: 1...4)
            #expect(keys.count >= 2 && keys.allSatisfy(\.isValid), "\(preset)")
            #expect(keys.first?.time == 1 && abs((keys.last?.time ?? 0) - 4) < 1e-9, "\(preset)")
        }
        #expect(CameraPreset.pushIn.keys(over: 2...2).isEmpty)
    }

    @Test func highlightDrawsOnStaysAndFades() {
        let mark = PictureHighlight(id: "h", rect: .init(x: 0.1, y: 0.1, width: 0.2, height: 0.2), start: 1, end: 3, draw: 1)
        #expect(mark.state(at: 0.9) == nil && mark.state(at: 3) == nil)
        #expect(mark.state(at: 1)?.drawn == 0 && mark.state(at: 2)?.drawn == 1 && mark.state(at: 2)?.opacity == 1)
        #expect(abs((mark.state(at: 2.9)?.opacity ?? 0) - 0.5) < 1e-6)
        var bad = mark
        bad.color = "orange"
        #expect(!bad.isValid && bad.state(at: 2) == nil)
    }

    @Test func oldCutawaysDecodeAndNewFieldsRoundTripAndReachTheTimeline() throws {
        let old = Data(#"{"id":"g","start":{"t":0},"end":{"t":2},"placement":"full","kind":"photo","asset":"a.png"}"#.utf8)
        var clip = try JSONDecoder().decode(Cutaway.self, from: old)
        #expect(clip.camera == nil && clip.highlights == nil)
        #expect(!String(decoding: try JSONEncoder().encode(clip), as: UTF8.self).contains("camera"))
        clip.camera = CameraPreset.tabletop.keys(over: 0...2)
        clip.highlights = [.init(id: "h", rect: .full), .init(id: "bad", rect: .full, color: "x")]
        clip.manualRange = 0...2
        #expect(try JSONDecoder().decode(Cutaway.self, from: JSONEncoder().encode(clip)) == clip)
        let map = TimelineMap(cuts: [Cut(id: "c", source: "s", in: 0, out: 5)])
        let shown = TimelineBuilder.mapCutaways([clip], words: nil, map: map, talentSourceId: "s", format: .vertical1080).kept.first
        #expect(shown?.camera == clip.camera && shown?.highlights?.map(\.id) == ["h"])
    }
}
