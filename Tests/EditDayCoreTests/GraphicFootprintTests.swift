@testable import EditDayCore
import Testing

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
}
