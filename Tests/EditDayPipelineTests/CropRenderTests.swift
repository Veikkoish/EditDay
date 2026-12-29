import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayGraphics
@testable import EditDayMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditDayPipeline

/// D7: `params.crop` selects part of the upright asset before cover-fit (photo via the layer provider, video in
/// the compositor), with slow push applied after the crop.
@Suite(.heavyMedia, .enabled(if: hasFFmpeg)) struct CropRenderTests {
    /// Quadrant colors (top-left, top-right, bottom-left, bottom-right), RGB.
    static let colors: [[UInt8]] = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0]]
    static let ffColors = ["red", "lime", "blue", "yellow"]

    let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-crop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func ffmpeg(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        p.arguments = ["-v", "error", "-y"] + args
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    func quadrantPNG(width: Int, height: Int) throws -> URL {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let w = CGFloat(width) / 2, h = CGFloat(height) / 2
        // CG origin is bottom-left: top-left quadrant is y = h.
        let rects = [CGRect(x: 0, y: h, width: w, height: h), CGRect(x: w, y: h, width: w, height: h),
                     CGRect(x: 0, y: 0, width: w, height: h), CGRect(x: w, y: 0, width: w, height: h)]
        for (rect, c) in zip(rects, Self.colors) {
            ctx.setFillColor(red: CGFloat(c[0]) / 255, green: CGFloat(c[1]) / 255, blue: CGFloat(c[2]) / 255, alpha: 1)
            ctx.fill(rect)
        }
        let image = try #require(ctx.makeImage())
        let url = dir.appendingPathComponent("quad-\(width).png")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    func quadrantVideo(width: Int, height: Int) throws -> URL {
        let url = dir.appendingPathComponent("quad-\(width).mp4")
        let w = width / 2, h = height / 2
        let c = Self.ffColors
        let filter = "color=c=\(c[0]):s=\(width)x\(height):r=30:d=2,"
            + "drawbox=x=\(w):y=0:w=\(w):h=\(h):color=\(c[1]):t=fill,"
            + "drawbox=x=0:y=\(h):w=\(w):h=\(h):color=\(c[2]):t=fill,"
            + "drawbox=x=\(w):y=\(h):w=\(w):h=\(h):color=\(c[3]):t=fill"
        try ffmpeg(["-f", "lavfi", "-i", filter, "-vf", "scale=out_color_matrix=bt709", "-c:v", "libx264", "-crf", "1",
                    "-pix_fmt", "yuv420p", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
                    url.path])
        return url
    }

    func aRoll() throws -> URL {
        let url = dir.appendingPathComponent("a.mp4")
        try ffmpeg(["-f", "lavfi", "-i", "color=c=gray:s=270x480:r=30:d=2", "-c:v", "libx264", "-pix_fmt", "yuv420p", url.path])
        return url
    }

    /// Renders output time `t` of a 2 s timeline whose cutaway `c` covers 0–2 s.
    func frame(_ c: RenderTimeline.Cutaway, asset: URL, at t: Double, stills: [String: RenderLayerProvider.Still]) async throws
        -> (pixels: [UInt8], width: Int, height: Int)
    {
        let timeline = RenderTimeline(width: 270, height: 480, fps: 30,
                                      segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 2, outputStart: 0)],
                                      captions: [], cutaways: [c])
        let renderID = UUID()
        let style = try StyleLoader.load(name: "default").caption
        OverlayRegistry.register(RenderLayerProvider(style: style, captionPlacement: .fullFrame, stills: stills),
                                 for: renderID)
        defer { OverlayRegistry.unregister(renderID) }
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": try aRoll()],
                                                       cutawayAssets: [c.id: asset], renderID: renderID)
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
        return rgba(image)
    }

    func rgba(_ image: CGImage) -> (pixels: [UInt8], width: Int, height: Int) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (px, w, h)
    }

    /// Every probe (corners inset 2 px, center) is `color` within `tolerance`.
    func expectUniform(_ f: (pixels: [UInt8], width: Int, height: Int), _ color: [UInt8], tolerance: Int,
                       _ label: String) {
        let probes = [(2, 2), (f.width - 3, 2), (2, f.height - 3), (f.width - 3, f.height - 3), (f.width / 2, f.height / 2)]
        for (x, y) in probes {
            let i = (y * f.width + x) * 4
            let got = Array(f.pixels[i..<(i + 3)])
            let ok = zip(got, color).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
            #expect(ok, "\(label) at (\(x),\(y)): \(got) vs \(color)")
        }
    }

    static let quadrants = [NormalizedRect(x: 0, y: 0, width: 0.5, height: 0.5),
                            NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
                            NormalizedRect(x: 0, y: 0.5, width: 0.5, height: 0.5),
                            NormalizedRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)]

    @Test(arguments: [(1080, 1920), (540, 960)])
    func photoCropSelectsOneQuadrant(size: (Int, Int)) async throws {
        let png = try quadrantPNG(width: size.0, height: size.1)
        for (q, rect) in Self.quadrants.enumerated() {
            for push in [false, true] {
                let c = RenderTimeline.Cutaway(id: "p", kind: "photo", asset: "quad.png", outputStart: 0, outputEnd: 2,
                                               motion: push ? "slow-push" : nil, crop: rect)
                let stills = ["p": RenderLayerProvider.Still(url: png, placement: .fullFrame, crop: c.validCrop)]
                let f = try await frame(c, asset: png, at: push ? 1.9 : 0.5, stills: stills)
                expectUniform(f, Self.colors[q], tolerance: 2, "photo \(size) q\(q) push \(push)")
            }
        }
    }

    @Test(arguments: [(1080, 1920), (540, 960)])
    func videoCropSelectsOneQuadrant(size: (Int, Int)) async throws {
        let mp4 = try quadrantVideo(width: size.0, height: size.1)
        // Reference: the asset's own decoded quadrant colors (the encoder's YUV round trip is not under test).
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: mp4))
        let ref = rgba(try await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image)
        let colors = [(1, 1), (3, 1), (1, 3), (3, 3)].map { qx, qy -> [UInt8] in
            let i = ((qy * ref.height / 4) * ref.width + qx * ref.width / 4) * 4
            return Array(ref.pixels[i..<(i + 3)])
        }
        for (q, rect) in Self.quadrants.enumerated() {
            for push in [false, true] {
                let c = RenderTimeline.Cutaway(id: "v", kind: "video", asset: "quad.mp4", outputStart: 0, outputEnd: 2,
                                               motion: push ? "slow-push" : nil, crop: rect)
                let f = try await frame(c, asset: mp4, at: push ? 1.9 : 0.5, stills: [:])
                expectUniform(f, colors[q], tolerance: 2, "video \(size) q\(q) push \(push)")
            }
        }
    }

    @Test func rotatedVideoCropsInTheUprightFrame() async throws {
        let plain = try quadrantVideo(width: 540, height: 960)
        let rotated = dir.appendingPathComponent("rotated.mp4")
        try ffmpeg(["-display_rotation", "-90", "-i", plain.path, "-c", "copy", rotated.path])
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: rotated))
        gen.appliesPreferredTrackTransform = true
        let ref = rgba(try await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image)
        #expect(ref.width > ref.height)  // displays landscape
        for (q, rect) in Self.quadrants.enumerated() {
            let qx = q % 2 == 0 ? 1 : 3, qy = q < 2 ? 1 : 3
            let i = ((qy * ref.height / 4) * ref.width + qx * ref.width / 4) * 4
            let color = Array(ref.pixels[i..<(i + 3)])
            let c = RenderTimeline.Cutaway(id: "v", kind: "video", asset: "rotated.mp4", outputStart: 0, outputEnd: 2,
                                           motion: "slow-push", crop: rect)
            let f = try await frame(c, asset: rotated, at: 1.9, stills: [:])
            expectUniform(f, color, tolerance: 2, "rotated q\(q)")
        }
    }

    @Test func invalidCropIsIgnoredWithANote() async throws {
        let c = RenderTimeline.Cutaway(id: "v", kind: "video", asset: "quad.mp4", outputStart: 0, outputEnd: 2,
                                       crop: NormalizedRect(x: 0.8, y: 0, width: 0.5, height: 0.5))
        let timeline = RenderTimeline(width: 270, height: 480, fps: 30,
                                      segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 2, outputStart: 0)],
                                      captions: [], cutaways: [c])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": try aRoll()],
                                                       cutawayAssets: ["v": try quadrantVideo(width: 540, height: 960)],
                                                       renderID: UUID())
        #expect(built.cutawayNotes.contains { $0.contains("crop ignored") })
    }
}
