import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Marks on a white 400×300 picture (`CameraRig`). The test ellipse is 80×60 picture px around the middle:
/// radii 48×36 px on the canvas at zoom 2.
@Suite(.heavyMedia) struct HighlightRenderTests {
    typealias Rig = CameraRig
    static let rect = NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)

    static func mark(_ shape: PictureHighlight.Shape, start: Double = 0, end: Double? = nil, draw: Double = 0)
        -> PictureHighlight {
        PictureHighlight(id: "h", shape: shape, rect: rect, start: start, end: end, draw: draw, width: 0.02)
    }

    static func frame(_ mark: PictureHighlight, _ view: CameraView? = .init(zoom: 2), motion: String? = nil,
                      at time: Double = 0.5) async throws -> Rig.Frame {
        try await Rig.still(try Rig.picture(400, 300, []), camera: view.map(Rig.hold), highlights: [mark],
                            motion: motion, at: time)
    }

    @Test func ellipseDrawsClockwiseFromTheUpperLeftThenLeaves() async throws {
        let mark = Self.mark(.ellipse, start: 0.2, end: 0.9, draw: 0.4)
        let top = (80, 126), right = (128, 162), bottom = (80, 198), left = (32, 162)
        let before = try await Self.frame(mark, at: 0.1)
        for p in [top, right, bottom, left] { #expect(before.isNear(p.0, p.1, Rig.white)) }
        let early = try await Self.frame(mark, at: 0.25)
        #expect(early.isNear(top.0, top.1, Rig.orange), "\(early.at(top.0, top.1))")
        for p in [right, bottom, left] { #expect(early.isNear(p.0, p.1, Rig.white)) }
        let done = try await Self.frame(mark, at: 0.65)
        for p in [top, right, bottom, left] {
            #expect(done.isNear(p.0, p.1, Rig.orange), "\(p): \(done.at(p.0, p.1))")
        }
        #expect(done.isNear(80, 162, Rig.white))
        let gone = try await Self.frame(mark, at: 0.95)
        #expect(!done.isNear(80, 126, Rig.white) && gone.isNear(top.0, top.1, Rig.white))
    }

    @Test func markFollowsTheCameraAndKeepsItsWidth() async throws {
        // Looking 40 picture px to the right moves the mark 48 px to the left.
        let panned = try await Self.frame(Self.mark(.ellipse), .init(x: 0.6, zoom: 2))
        #expect(panned.isNear(32, 126, Rig.orange) && panned.isNear(80, 162, Rig.orange))
        // The bottom edge, 30 picture px below the middle, is on the left after a quarter turn clockwise.
        let turned = try await Self.frame(Self.mark(.underline), .init(zoom: 2, rotation: 90))
        #expect(turned.isNear(44, 162, Rig.orange) && turned.isNear(80, 198, Rig.white))
        for (zoom, y) in [(1.0, 180), (3.0, 216)] {
            let f = try await Self.frame(Self.mark(.underline), .init(zoom: zoom))
            let thick = (y - 20..<y + 20).filter { !f.isNear(80, $0, Rig.white, 60) }.count
            #expect((3...5).contains(thick), "zoom \(zoom): \(thick) px")
        }
    }

    @Test func markWithoutCameraSitsOnThePictureAndFollowsTheSlowPush() async throws {
        let flat = try await Self.frame(Self.mark(.ellipse), nil)
        #expect(flat.isNear(80, 144, Rig.orange) && flat.isNear(104, 162, Rig.orange) && flat.isNear(80, 162, Rig.white))
        let size = PicturePlacement(box: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                    pictureSize: CGSize(width: 10, height: 10), view: .init(zoom: 1.04))
        #expect(abs(CGPoint(x: 10, y: 5).applying(size.transform).x - 1020) < 1e-6)
        let pushed = try await Self.frame(Self.mark(.ellipse), nil, motion: "slow-push", at: 0.95)
        #expect(pushed.isNear(80, 143, Rig.orange), "\(pushed.at(80, 143))")
    }

    @Test func hiddenMarkLeavesThePlainPictureUntouched() async throws {
        let image = try Rig.quadrants()
        let plain = try await Rig.still(image, motion: "slow-push")
        let marked = try await Rig.still(image, highlights: [Self.mark(.box, start: 0.8)], motion: "slow-push")
        #expect(plain.pixels == marked.pixels)
    }

    @Test func boxTracesARoundedRectangle() async throws {
        let done = try await Self.frame(Self.mark(.box))
        for (x, y) in [(80, 126), (128, 162), (80, 198), (32, 162)] { #expect(done.isNear(x, y, Rig.orange)) }
        #expect(done.isNear(32, 126, Rig.white, 40), "corner is not rounded")
        let early = try await Self.frame(Self.mark(.box, start: 0.4, draw: 0.8))
        #expect(early.isNear(60, 126, Rig.orange) && early.isNear(32, 162, Rig.white))
    }

    @Test func spotlightDimsOnlyAround() async throws {
        let lit = try await Self.frame(Self.mark(.spotlight))
        #expect(lit.isNear(80, 162, Rig.white) && lit.isNear(60, 135, Rig.white))
        for (x, y) in [(22, 74), (137, 249), (80, 110), (22, 162)] {
            #expect(lit.isNear(x, y, [115, 115, 115], 3), "(\(x),\(y)): \(lit.at(x, y))")
        }
        #expect(!lit.isNear(10, 162, [115, 115, 115], 3), "dimmed outside the box")
        // Half way through its fade it has settled three quarters.
        let half = try await Self.frame(Self.mark(.spotlight, start: 0.3, draw: 0.4))
        #expect(half.isNear(22, 74, [150, 150, 150], 4), "\(half.at(22, 74))")
    }

    /// Moves the test rect 0.2 of the picture to the right in one second.
    static func moving(_ shape: PictureHighlight.Shape) -> PictureHighlight {
        var mark = mark(shape)
        mark.path = MarkPath(seeds: [MarkSeed(time: 0, rect: rect)],
                             keys: [.init(time: 0, map: .identity), .init(time: 1, map: AffineMap(tx: 0.2))])
        return mark
    }

    @Test func followedMarkMovesWithItsPathUnderTheCamera() async throws {
        // Half way: 0.1 of 400 px at 1.2 px each is 48 px to the right.
        let f = try await Self.frame(Self.moving(.spotlight))
        #expect(f.isNear(128, 162, Rig.white) && f.isNear(60, 162, [115, 115, 115], 3), "\(f.at(60, 162))")
        var turned = Self.mark(.underline)
        turned.path = MarkPath(seeds: [MarkSeed(time: 0, rect: Self.rect)],
                               keys: [.init(time: 0, map: AffineMap(a: 1, d: 1, ty: -0.2))])
        let raised = try await Self.frame(turned, at: 0.05)
        #expect(raised.isNear(80, 126, Rig.orange), "\(raised.at(80, 126))")
    }

    @Test func softRoundSpotlightAndItsStrength() async throws {
        var mark = Self.mark(.spotlight)
        mark.round = true; mark.soft = 0.1; mark.dim = 0.8
        let f = try await Self.frame(mark)
        #expect(f.isNear(80, 162, Rig.white, 12) && f.isNear(25, 80, [51, 51, 51], 6), "\(f.at(80, 162)) \(f.at(25, 80))")
        // The corner of the box is outside the oval, and the edge has values between.
        #expect(!f.isNear(36, 130, Rig.white, 40) && !f.isNear(128, 162, Rig.white, 20) && !f.isNear(128, 162, [51, 51, 51], 20))
        mark.points = [.init(x: 0.4, y: 0.4), .init(x: 0.6, y: 0.4), .init(x: 0.5, y: 0.6)]
        mark.round = nil; mark.soft = nil
        let triangle = try await Self.frame(mark)
        #expect(triangle.isNear(80, 150, Rig.white) && triangle.isNear(45, 190, [51, 51, 51], 6))
    }

    /// A V1 clip that starts 2 s into its file, at double speed: marks count file seconds.
    @Test func marksOnV1AreUnderTheClipsClockAndZoom() async throws {
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        func frame(_ marks: [PictureHighlight]?, zoom: Double? = nil, section: CompositionSection? = nil) async throws -> Rig.Frame {
            var segment = RenderTimeline.Segment(sourceId: "a", sourceIn: 0.2, sourceOut: 1, outputStart: 0)
            segment.cutID = "c1"
            segment.highlights = marks
            segment.zoomKeyframes = zoom.map { [ZoomKeyframe(sourceTime: 0, scale: $0)] }
            var timeline = RenderTimeline(width: 200, height: 360, fps: 30, segments: [segment], captions: [])
            timeline.compositionSections = section.map { [$0] } ?? []
            let id = UUID()
            OverlayRegistry.register(RedCaptionProvider(stills: [:]), for: id)
            defer { OverlayRegistry.unregister(id) }
            let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: id)
            let generator = AVAssetImageGenerator(asset: built.composition)
            generator.videoComposition = built.videoComposition
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let image = try await generator.image(at: CMTime(seconds: 0.3, preferredTimescale: 600)).image
            let (pixels, width, _) = RenderTestSupport.rgba(try #require(image.copy(colorSpace: CGColorSpaceCreateDeviceRGB())))
            return Rig.Frame(pixels: pixels, width: width)
        }
        var mark = PictureHighlight(id: "h", shape: .spotlight, rect: .init(x: 0.4, y: 0.4, width: 0.2, height: 0.2), start: 0.45, draw: 0)
        mark.dim = 1
        let plain = try await frame(nil), lit = try await frame([mark])
        #expect(lit.at(100, 180) == plain.at(100, 180) && lit.isNear(20, 20, [0, 0, 0]) && lit.isNear(100, 120, [0, 0, 0]))
        // Zoomed in twice, the lit part is twice as tall: 36 px to each side becomes 72.
        let zoomed = try await frame([mark], zoom: 2)
        #expect(!zoomed.isNear(100, 120, [0, 0, 0]) && zoomed.isNear(100, 90, [0, 0, 0]), "\(zoomed.at(100, 120))")
        // At half size in the lower half, the mark is on the small picture and the ground around it stays as it is.
        let small = try await frame([mark], section: CompositionSection(startMs: 0, endMs: 1000, mode: .video, centerX: 0.5, centerY: 0.75,
                                                                        scale: 0.5, colorHex: "#FFFFFF"))
        #expect(small.isNear(100, 60, Rig.white) && small.isNear(60, 200, [0, 0, 0]) && !small.isNear(100, 270, [0, 0, 0]) && !small.isNear(100, 270, Rig.white))
        mark.start = 0.6
        #expect(try await frame([mark]).pixels == plain.pixels)
    }
}
