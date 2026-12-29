import Foundation
import Testing
@testable import EditDayCore

@Suite struct GraphicFootprintTests {
    func cutaway(box: NormalizedRect = .full, fit: LayerPlacement.Fit = .cover, transform: OverlayTransform? = nil,
                 keys: [OverlayKeyframe]? = nil) -> RenderTimeline.Cutaway {
        RenderTimeline.Cutaway(id: "g", kind: "photo", asset: "a.png", outputStart: 2, outputEnd: 4,
                               placement: LayerPlacement(box: box, fit: fit), transform: transform, transformKeyframes: keys)
    }

    @Test func plainBackgroundHasNoFootprint() {
        #expect(cutaway().visibleFootprint(atOutput: 3) == nil)
    }

    @Test func nothingOutsideItsTimeRange() {
        let c = cutaway(transform: OverlayTransform(x: 0.2))
        #expect(c.visibleFootprint(atOutput: 1.9) == nil && c.visibleFootprint(atOutput: 4) == nil)
        #expect(c.visibleFootprint(atOutput: 2) != nil)
    }

    @Test func movedGraphicFollowsItsTransform() throws {
        let r = try #require(cutaway(transform: OverlayTransform(x: 0.2)).visibleFootprint(atOutput: 3))
        #expect(abs(r.x - 0.2) < 1e-9 && abs(r.width - 1) < 1e-9)
    }

    @Test func keyframesAreReadFromTheGraphicsOwnStart() throws {
        let keys = [OverlayKeyframe(time: 0, transform: OverlayTransform(x: 0), interpolation: .linear),
                    OverlayKeyframe(time: 2, transform: OverlayTransform(x: 0.4), interpolation: .linear)]
        let r = try #require(cutaway(keys: keys).visibleFootprint(atOutput: 3))
        #expect(abs(r.x - 0.2) < 1e-6)
    }

    @Test func aTurnedPictureTakesTheRoomOfItsCorners() throws {
        // 270 x 480 pixels on a 1080 x 1920 page, turned a quarter: 480 x 270.
        var c = cutaway(box: NormalizedRect(x: 0.375, y: 0.375, width: 0.25, height: 0.25), transform: OverlayTransform(rotation: 90))
        c.pivot = OverlayPivot(aspect: 9.0 / 16)
        let r = try #require(c.visibleFootprint(atOutput: 3))
        #expect(abs(r.width - 480.0 / 1080) < 1e-9 && abs(r.height - 270.0 / 1920) < 1e-9)
        #expect(abs(r.x + r.width / 2 - 0.5) < 1e-9 && abs(r.y + r.height / 2 - 0.5) < 1e-9)
        // One that covered the canvas no longer does.
        #expect(cutaway(transform: OverlayTransform(rotation: 10)).visibleFootprint(atOutput: 3) != nil)
    }

    @Test func anUprightTransformIsSavedAsBefore() throws {
        let old = #"{"x":0.1,"y":0,"scale":1,"opacity":1}"#
        let read = try JSONDecoder().decode(OverlayTransform.self, from: Data(old.utf8))
        #expect(read == OverlayTransform(x: 0.1) && read.rotation == 0)
        #expect(!String(decoding: try JSONEncoder().encode(read), as: UTF8.self).contains("rotation"))
        let turned = OverlayTransform(rotation: -30)
        #expect(try JSONDecoder().decode(OverlayTransform.self, from: JSONEncoder().encode(turned)) == turned)
        #expect(turned.moves && !turned.isIdentity && !OverlayTransform(rotation: 361).isValid)
        let keys = [OverlayKeyframe(time: 0, transform: .init(), interpolation: .linear), OverlayKeyframe(time: 2, transform: .init(rotation: 90))]
        #expect(abs(OverlayKeyframe.value(at: 1, keys: keys).rotation - 45) < 1e-9)
    }
}
