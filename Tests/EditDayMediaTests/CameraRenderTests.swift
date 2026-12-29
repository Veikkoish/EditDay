import AVFoundation
import CoreGraphics
import CoreImage
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Stills and videos seen through a camera path, inside an off-center box whose aspect differs from the picture's.
enum CameraRig {
    static let canvas = CGSize(width: 200, height: 360)
    /// 120×180 px at (20, 72); center (80, 162). A 400×300 picture covers it at 0.6×.
    static let box = NormalizedRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5)
    static let red: [UInt8] = [255, 0, 0], green: [UInt8] = [0, 255, 0], blue: [UInt8] = [0, 0, 255]
    static let yellow: [UInt8] = [255, 255, 0], white: [UInt8] = [255, 255, 255], orange: [UInt8] = [255, 159, 10]

    struct Frame: CustomTestStringConvertible {
        let pixels: [UInt8], width: Int
        var testDescription: String { "frame \(width) px wide" }
        func at(_ x: Int, _ y: Int) -> [UInt8] { let i = (y * width + x) * 4; return Array(pixels[i..<(i + 3)]) }
        func isNear(_ x: Int, _ y: Int, _ color: [UInt8], _ tolerance: Int = 6) -> Bool {
            zip(at(x, y), color).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
        }
    }

    /// Rects are in picture pixels, top-left origin.
    static func picture(_ width: Int, _ height: Int, _ fills: [(CGRect, [UInt8])]) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (r, c) in [(CGRect(x: 0, y: 0, width: width, height: height), white)] + fills {
            ctx.setFillColor(red: CGFloat(c[0]) / 255, green: CGFloat(c[1]) / 255, blue: CGFloat(c[2]) / 255, alpha: 1)
            ctx.fill(CGRect(x: r.minX, y: CGFloat(height) - r.maxY, width: r.width, height: r.height))
        }
        return try #require(ctx.makeImage())
    }

    static func quadrants() throws -> CGImage {
        try picture(400, 300, [(CGRect(x: 0, y: 0, width: 200, height: 150), red),
                               (CGRect(x: 200, y: 0, width: 200, height: 150), green),
                               (CGRect(x: 0, y: 150, width: 200, height: 150), blue),
                               (CGRect(x: 200, y: 150, width: 200, height: 150), yellow)])
    }

    /// Vertical one-pixel black and white stripes.
    static func stripes() throws -> CGImage {
        try picture(1200, 1800, stride(from: 0, to: 1200, by: 2).map {
            (CGRect(x: $0, y: 0, width: 1, height: 1800), [0, 0, 0])
        })
    }

    static func hold(_ view: CameraView) -> [CameraKeyframe] { [CameraKeyframe(time: 0, view: view)] }

    static func still(_ image: CGImage, camera: [CameraKeyframe]? = nil, highlights: [PictureHighlight]? = nil,
                      motion: String? = nil, mediaOffset: Double = 0, at time: Double = 0.5) async throws -> Frame {
        try await frame(.init(id: "p", kind: "photo", asset: "p.png", outputStart: 0, outputEnd: 1, motion: motion,
                              placement: LayerPlacement(box: box, fit: .cover), mediaOffset: mediaOffset,
                              camera: camera, highlights: highlights),
                        asset: try CutawayRenderTests.fixture("still64", "png"), image: image, at: time)
    }

    static func frame(_ cutaway: RenderTimeline.Cutaway, asset: URL, image: CGImage? = nil,
                      at time: Double) async throws -> Frame {
        let timeline = RenderTimeline(width: Int(canvas.width), height: Int(canvas.height), fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)], captions: [], cutaways: [cutaway])
        let renderID = UUID()
        var stills: [String: OverlayImage] = [:]
        if let image {
            let r = SafeArea.coverRect(imageAspect: Double(image.width) / Double(image.height),
                                       box: cutaway.placement.box, canvasAspect: canvas.width / canvas.height)
            stills[cutaway.id] = OverlayImage(image: image, frame: CGRect(
                x: r.x * canvas.width, y: r.y * canvas.height,
                width: r.width * canvas.width, height: r.height * canvas.height))
        }
        OverlayRegistry.register(RedCaptionProvider(stills: stills), for: renderID)
        defer { OverlayRegistry.unregister(renderID) }
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
                                                       cutawayAssets: [cutaway.id: asset], renderID: renderID)
        #expect(built.cutawayNotes.isEmpty)
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        // The values the compositor wrote, without converting its Rec. 709 tag to another space.
        let untagged = try #require(result.copy(colorSpace: CGColorSpaceCreateDeviceRGB()))
        let (pixels, width, _) = RenderTestSupport.rgba(untagged)
        return Frame(pixels: pixels, width: width)
    }
}

@Suite(.heavyMedia) struct CameraRenderTests {
    typealias Rig = CameraRig

    @Test func cameraCentersEachQuadrant() async throws {
        let image = try Rig.quadrants()
        for (x, y, color) in [(0.25, 0.25, Rig.red), (0.75, 0.25, Rig.green), (0.25, 0.75, Rig.blue),
                              (0.75, 0.75, Rig.yellow)] {
            let f = try await Rig.still(image, camera: Rig.hold(.init(x: x, y: y, zoom: 3)))
            for (px, py) in [(80, 162), (23, 75), (136, 75), (23, 248), (136, 248)] {
                #expect(f.isNear(px, py, color), "(\(x),\(y)) at (\(px),\(py)): \(f.at(px, py))")
            }
        }
    }

    @Test func moveIsHalfwayAtItsMiddleInOverlayTime() async throws {
        let keys = [CameraKeyframe(time: 2, view: .init(x: 0.25, y: 0.25, zoom: 3), interpolation: .linear),
                    CameraKeyframe(time: 3, view: .init(x: 0.75, y: 0.25, zoom: 3))]
        let f = try await Rig.still(try Rig.quadrants(), camera: keys, mediaOffset: 2)
        #expect(f.isNear(74, 162, Rig.red) && f.isNear(86, 162, Rig.green), "\(f.at(74, 162)) \(f.at(86, 162))")
    }

    @Test func positiveRotationTurnsThePictureClockwise() async throws {
        // A mark 45 px above the middle of the picture: 27 px on the canvas.
        let image = try Rig.picture(400, 300, [(CGRect(x: 190, y: 95, width: 20, height: 20), Rig.red)])
        let up = try await Rig.still(image, camera: Rig.hold(.init()))
        #expect(up.isNear(80, 135, Rig.red) && up.isNear(107, 162, Rig.white))
        let right = try await Rig.still(image, camera: Rig.hold(.init(rotation: 90)))
        #expect(right.isNear(107, 162, Rig.red) && right.isNear(80, 135, Rig.white) && right.isNear(53, 162, Rig.white))
    }

    @Test func viewStopsAtThePictureEdge() async throws {
        let image = try Rig.quadrants()
        let asked = try await Rig.still(image, camera: Rig.hold(.init(x: 0, y: 0)))
        let nearest = try await Rig.still(image, camera: Rig.hold(.init(x: 0.25, y: 0.5)))
        #expect(asked.pixels == nearest.pixels)
        #expect(asked.isNear(80, 200, Rig.blue) && asked.isNear(80, 120, Rig.red))
    }

    @Test func edgesContinueWhereThePictureDoesNotReach() async throws {
        let image = try Rig.picture(400, 300, [(CGRect(x: 100, y: 75, width: 200, height: 150), Rig.blue)])
        for view in [CameraView(zoom: 0.3), CameraView(zoom: 0.6, rotation: 30)] {
            let f = try await Rig.still(image, camera: Rig.hold(view))
            #expect(f.isNear(80, 162, Rig.blue))
            for (x, y) in [(20, 72), (139, 72), (20, 251), (139, 251), (80, 72), (80, 251)] {
                #expect(f.isNear(x, y, Rig.white, 1), "\(view) at (\(x),\(y)): \(f.at(x, y))")
            }
        }
    }

    @Test func plainCameraMatchesNoCameraAndWinsOverSlowPush() async throws {
        let image = try Rig.quadrants()
        let plain = try await Rig.still(image)
        let camera = try await Rig.still(image, camera: Rig.hold(.init()))
        let differing = zip(plain.pixels, camera.pixels).filter { abs(Int($0) - Int($1)) > 3 }.count
        #expect(differing < plain.pixels.count / 50, "\(differing)")
        let pushed = try await Rig.still(image, camera: Rig.hold(.init()), motion: "slow-push", at: 0.9)
        let still = try await Rig.still(image, camera: Rig.hold(.init()), at: 0.9)
        #expect(pushed.pixels == still.pixels)
    }

    @Test func fineDetailIsSharpUpCloseAndEvenFromAfar() async throws {
        let image = try Rig.stripes()
        func row(_ zoom: Double, x: Double = 0.5) async throws -> [Int] {
            let f = try await Rig.still(image, camera: Rig.hold(.init(x: x, zoom: zoom)))
            return (24..<136).map { Int(f.at($0, 162)[0]) }
        }
        // 1:1 with the picture's own pixels, far beyond the 120 px the box has at zoom 1.
        let near = try await row(10, x: 0.5)
        #expect((near.max() ?? 0) - (near.min() ?? 0) > 200, "blurred: \(near.prefix(8))")
        for zoom in [1.0, 1.3, 1.7, 2.4, 3.1] {
            let far = try await row(zoom)
            #expect((far.max() ?? 0) - (far.min() ?? 255) <= 24, "moiré at \(zoom): \(far.min() ?? 0)…\(far.max() ?? 0)")
        }
    }

    @Test(.enabled(if: renderHasFFmpeg))
    func videoKeepsItsCropUnderTheCamera() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("v.mp4")
        try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=red:s=400x300:r=30:d=2,"
            + "drawbox=x=200:y=0:w=200:h=150:color=lime:t=fill,drawbox=x=300:y=0:w=100:h=150:color=blue:t=fill",
            "-c:v", "libx264", "-crf", "4", "-pix_fmt", "yuv420p", url.path])
        // The crop is the green and blue top right quarter; the red around it must never show.
        func frame(_ view: CameraView) async throws -> Rig.Frame {
            try await Rig.frame(.init(id: "v", kind: "video", asset: "v.mp4", outputStart: 0, outputEnd: 1,
                                      placement: LayerPlacement(box: Rig.box, fit: .cover),
                                      crop: .init(x: 0.5, y: 0, width: 0.5, height: 0.5), mediaOffset: 0.5,
                                      camera: [CameraKeyframe(time: 0, view: .init(), interpolation: .linear),
                                               CameraKeyframe(time: 1, view: view)]), asset: url, at: 0.5)
        }
        let left = try await frame(.init(x: 0.2, y: 0.5, zoom: 4))
        #expect(left.at(80, 162)[1] > 200 && left.at(80, 162)[0] < 60, "\(left.at(80, 162))")
        let right = try await frame(.init(x: 0.8, y: 0.5, zoom: 4))
        #expect(right.at(80, 162)[2] > 200 && right.at(80, 162)[0] < 60, "\(right.at(80, 162))")
        let far = try await frame(.init(zoom: 0.3))
        for y in stride(from: 73, to: 251, by: 8) {
            for x in stride(from: 21, to: 139, by: 6) { #expect(far.at(x, y)[0] < 80, "red at (\(x),\(y))") }
        }
    }
}
