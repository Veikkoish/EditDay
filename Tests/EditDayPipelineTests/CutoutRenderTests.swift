import AVFoundation
import CoreGraphics
import CoreImage
import EditDayCore
import EditDayMedia
import EditDayVision
import Foundation
import Testing
@testable import EditDayPipeline

private func ffmpeg(_ args: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
    p.arguments = ["-y", "-v", "error"] + args
    try p.run()
    p.waitUntilExit()
    #expect(p.terminationStatus == 0)
}

/// RGBA8 pixels of `image`.
struct CutoutPixels {
    let width: Int, height: Int, data: [UInt8]
    init(_ image: CGImage) {
        width = image.width; height = image.height
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = CGContext(data: &buf, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        data = buf
    }
    func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }
}

/// A solid-color image background for every canvas.
private struct SolidBackground: LayerProvider {
    let color: CGColor
    func caption(index: Int, text: String, canvas: CGSize) -> OverlayImage? { nil }
    func still(cutawayID: String, canvas: CGSize) -> OverlayImage? { nil }
    func background(canvas: CGSize) -> OverlayImage? {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.setFillColor(color)
        ctx?.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return ctx?.makeImage().map { OverlayImage(image: $0, frame: CGRect(origin: .zero, size: canvas)) }
    }
}

@Suite(.heavyMedia, .serialized) struct CutoutRenderTests {
    /// 2 s 128×72 testsrc2 with a -90 display rotation (like SIM), upright 72×128.
    static func rotatedSource(in dir: URL) throws -> URL {
        let flat = dir.appendingPathComponent("flat.mp4"), rotated = dir.appendingPathComponent("rotated.mp4")
        try ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=128x72:rate=30:duration=2", "-pix_fmt", "yuv420p",
                    "-c:v", "libx264", "-crf", "12", flat.path])
        try ffmpeg(["-display_rotation", "-90", "-i", flat.path, "-c", "copy", rotated.path])
        return rotated
    }

    /// A content-dependent stand-in for Vision (`CIColorThreshold` of the upright frame): changes frame to frame.
    static let lumaMask: PersonMatte.MaskFunction = { frame, orientation in
        frame.oriented(orientation).applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5])
    }

    static func frames(_ built: BuiltComposition, at times: [Double]) async throws -> [CutoutPixels] {
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var out: [CutoutPixels] = []
        for t in times { out.append(CutoutPixels(try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image)) }
        return out
    }

    /// An upright top-left block (the left half, top third) as the "person": asymmetric under every rotation/flip.
    static let blockMask: PersonMatte.MaskFunction = { frame, orientation in
        let up = frame.oriented(orientation).extent
        let block = CGRect(x: up.minX, y: up.maxY - up.height / 3, width: up.width / 2, height: up.height / 3)
        return CIImage(color: .white).cropped(to: block).composited(over: CIImage(color: .black).cropped(to: up))
    }

    @Test(.enabled(if: hasFFmpeg)) func matteAlignsWithARotatedSource() async throws {
        let sb = try Sandbox()
        let source = try Self.rotatedSource(in: sb.root)
        let matte = sb.root.appendingPathComponent("matte.mov")
        let report = try await PersonMatte.generate(source: source, to: matte, mask: Self.blockMask)
        #expect(report.frames == 60)
        // The matte spans exactly the source's video track, so no frame falls back to plain A at a segment end.
        let srcRange = try await #require(try await AVURLAsset(url: source).loadTracks(withMediaType: .video).first).load(.timeRange)
        let matteRange = try await #require(try await AVURLAsset(url: matte).loadTracks(withMediaType: .video).first).load(.timeRange)
        #expect(matteRange == srcRange, "\(matteRange.start.seconds)+\(matteRange.duration.seconds) vs \(srcRange.start.seconds)+\(srcRange.duration.seconds)")
        let timeline = RenderTimeline(width: 72, height: 128, fps: 30,
                                      segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 2, outputStart: 0)], captions: [])
        let id = UUID()
        OverlayRegistry.register(SolidBackground(color: CGColor(red: 0, green: 1, blue: 0, alpha: 1)), for: id)
        defer { OverlayRegistry.unregister(id) }
        let cut = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: id,
                                                     cutout: CutoutInput(mattes: ["a": matte], background: .still))
        let plain = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: id)
        for t in [0.5, 1.5] {
            let c = try await Self.frames(cut, at: [t])[0], a = try await Self.frames(plain, at: [t])[0]
            #expect(c.width == 72 && c.height == 128)
            // Person = upright top-left block (x < 36, y < 43 from the top). Margins skip the resampled edge.
            var person = (n: 0, ok: 0), background = (n: 0, ok: 0)
            for y in 0..<c.height { for x in 0..<c.width {
                let p = a.rgb(x, y), q = c.rgb(x, y)
                if x < 33 && y < 40 {
                    person.n += 1
                    if abs(q.0 - p.0) <= 6 && abs(q.1 - p.1) <= 6 && abs(q.2 - p.2) <= 6 { person.ok += 1 }
                } else if x > 39 || y > 46 {
                    background.n += 1
                    if q.0 <= 6 && q.1 >= 249 && q.2 <= 6 { background.ok += 1 }
                }
            } }
            #expect(person.ok == person.n, "person block is A at \(t): \(person)")
            #expect(background.ok == background.n, "the rest is background at \(t): \(background)")
        }
    }

    @Test(.enabled(if: hasFFmpeg)) func cutoutStillsAreEqualUnderSequentialAndRandomAccess() async throws {
        let sb = try Sandbox()
        let source = try Self.rotatedSource(in: sb.root)
        let matte = sb.root.appendingPathComponent("matte.mov")
        _ = try await PersonMatte.generate(source: source, to: matte, mask: Self.lumaMask)
        // Jump cuts, out of source order.
        let timeline = RenderTimeline(width: 72, height: 128, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 1.0, sourceOut: 1.5, outputStart: 0),
            .init(sourceId: "a", sourceIn: 0.2, sourceOut: 0.8, outputStart: 0.5),
            .init(sourceId: "a", sourceIn: 1.6, sourceOut: 2.0, outputStart: 1.1),
        ], captions: [])
        let id = UUID()
        OverlayRegistry.register(SolidBackground(color: CGColor(red: 0.2, green: 0.3, blue: 0.9, alpha: 1)), for: id)
        defer { OverlayRegistry.unregister(id) }
        let input = CutoutInput(mattes: ["a": matte], background: .still)
        let times = [0.1, 0.3, 0.55, 0.9, 1.2, 1.4]
        let seq = try await Self.frames(try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
                                                                           renderID: id, cutout: input), at: times)
        let order = [3, 0, 5, 1, 4, 2]
        let shuffled = try await Self.frames(try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
                                                                                renderID: id, cutout: input),
                                             at: order.map { times[$0] })
        for (k, i) in order.enumerated() { #expect(shuffled[k].data == seq[i].data, "frame at \(times[i]) differs") }
        let reversed = try await Self.frames(try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
                                                                                renderID: id, cutout: input),
                                             at: times.reversed())
        for (k, i) in times.indices.reversed().enumerated() { #expect(reversed[k].data == seq[i].data) }
    }

    /// A cutout project with an image background, through the real project path: the cached matte (left half of the
    /// upright frame = person) is picked up by stills and by `eday render`, and the background is composited.
    @Test(.enabled(if: hasFFmpeg)) func imageBackgroundProjectComposites() async throws {
        let fx = try SessionFixture(video: true)
        try ffmpeg(["-f", "lavfi", "-i", "color=c=red:s=90x160", "-frames:v", "1",
                    fx.dir.appendingPathComponent("assets/bg.png").path])
        let project = try fx.store.load()
        let source = try #require(project.sources.first)
        let matte = fx.dir.appendingPathComponent(try #require(MatteCache.path(for: source)))
        _ = try await PersonMatte.generate(source: fx.dir.appendingPathComponent(source.path), to: matte) { frame, o in
            let up = frame.oriented(o).extent
            let left = CGRect(x: up.minX, y: up.minY, width: up.width / 2, height: up.height)
            return CIImage(color: .white).cropped(to: left).composited(over: CIImage(color: .black).cropped(to: up))
        }
        func still() async throws -> CutoutPixels {
            let session = try await ProjectSession.open(fx.dir, watch: false)
            return CutoutPixels(try await StillFrame.image(session, atOutput: 1.0))
        }
        let before = try await still()
        try fx.store.mutate(command: "layout") { p in
            p.layout = .cutout
            p.typedBackground = ProjectBackground(kind: .image, asset: "assets/bg.png")
            return "layout cutout"
        }
        let after = try await still()
        func isRed(_ p: (Int, Int, Int)) -> Bool { p.0 >= 240 && p.1 <= 15 && p.2 <= 15 }
        let w = after.width, h = after.height
        let right = stride(from: h / 8, to: h * 7 / 8, by: 16).map { after.rgb(w * 7 / 8, $0) }
        #expect(right.allSatisfy(isRed), "right half is background: \(right.prefix(3))")
        let leftSame = stride(from: h / 8, to: h * 7 / 8, by: 16).allSatisfy { y in
            let a = after.rgb(w / 8, y), b = before.rgb(w / 8, y)
            return abs(a.0 - b.0) <= 6 && abs(a.1 - b.1) <= 6 && abs(a.2 - b.2) <= 6
        }
        #expect(leftSame, "left half is the A frame")

        // eday render (preview preset) uses the same cached matte and background.
        var render = RenderProject(paths: fx.sb.paths)
        render.status = nil
        let summary = try await render.run(preview: true, projectDir: fx.dir)
        #expect(!(summary.notes ?? []).contains { $0.contains("matte") || $0.contains("background") }, "\(summary.notes ?? [])")
        let out = fx.dir.appendingPathComponent(summary.file)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frame = CutoutPixels(try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image)
        let p = frame.rgb(frame.width * 7 / 8, frame.height / 2)
        #expect(p.0 >= 220 && p.1 <= 40 && p.2 <= 40, "rendered background \(p)")
    }
}

extension CutoutRenderTests {
    @Test(.enabled(if: hasFFmpeg))
    func sectionLayersAgreeInStillsAndEncodedFrames() async throws {
        let fx = try SessionFixture(video: true)
        try ffmpeg(["-f", "lavfi", "-i", "color=c=red:s=90x160", "-frames:v", "1",
                    fx.dir.appendingPathComponent("assets/graphic.png").path])
        try fx.store.mutate(command: "sections") { project in
            project.compositionSections = [
                .init(startMs: 0, endMs: 1000, mode: .hidden, colorHex: "#0000FF"),
                .init(startMs: 1000, endMs: 2000, mode: .video, centerX: 0.25, scale: 0.5, colorHex: "#00FF00"),
                .init(startMs: 2000, endMs: 3000, mode: .cutout, graphicsBehind: true),
                .init(startMs: 3000, endMs: 4000, mode: .cutout),
            ]
            project.cutaways = [.init(id: "g", start: .t(2), end: .t(4), kind: .photo, asset: "assets/graphic.png")]
            return "sections"
        }
        let session = try await ProjectSession.open(fx.dir, watch: false)
        let missing = CutoutPixels(try await StillFrame.image(session, atOutput: 0.5))
        #expect(missing.rgb(8, 8).2 > 230)
        let source = try #require(fx.store.load().sources.first)
        let matte = fx.dir.appendingPathComponent(try #require(MatteCache.path(for: source)))
        #expect(!FileManager.default.fileExists(atPath: matte.path))
        _ = try await PersonMatte.generate(source: fx.dir.appendingPathComponent(source.path), to: matte) { frame, o in
            let rect = frame.oriented(o).extent
            let half = CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)
            return CIImage(color: .white).cropped(to: half).composited(over: CIImage(color: .black).cropped(to: rect))
        }
        let summary = try await RenderProject(paths: fx.sb.paths).run(preview: true, projectDir: fx.dir)
        let asset = AVURLAsset(url: fx.dir.appendingPathComponent(summary.file))
        let audio = try await asset.loadTracks(withMediaType: .audio)
        #expect(!audio.isEmpty)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for t in [0.5, 1.0, 2.5, 3.0] {
            let frame = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
            let still = try await StillFrame.image(session, atOutput: t)
            for pixels in [CutoutPixels(frame), CutoutPixels(still)] {
                let left = pixels.rgb(pixels.width / 4, pixels.height / 2)
                let right = pixels.rgb(pixels.width * 3 / 4, pixels.height / 2)
                func red(_ p: (Int, Int, Int)) -> Bool { p.0 > 210 && p.1 < 45 && p.2 < 45 }
                switch t {
                case 0.5: #expect(right.2 > 220 && right.0 < 30 && right.1 < 30)
                case 1: #expect(right.1 > 220 && right.0 < 30 && right.2 < 30)
                case 2.5: #expect(!red(left) && red(right), "behind \(left) \(right)")
                default: #expect(red(left) && red(right), "in front \(left) \(right)")
                }
            }
        }
    }
}
