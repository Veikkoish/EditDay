import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

let renderHasFFmpeg = testFFmpeg != nil

enum RenderTestSupport {
    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func run(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(testFFmpeg))
        p.arguments = ["-v", "error", "-y"] + args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// 4 s 320×180 testsrc2 + 1 kHz sine at −30 dBFS mono AAC, display rotation −90 (displays 180×320).
    static func makeRotatedSource(in dir: URL) throws -> URL {
        let plain = dir.appendingPathComponent("plain.mp4"), rotated = dir.appendingPathComponent("rotated.mp4")
        try run(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30:duration=4",
                 "-f", "lavfi", "-i", "aevalsrc=0.0316228*sin(2*PI*1000*t):s=48000:d=4",
                 "-c:v", "libx264", "-crf", "16", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k", "-ac", "1",
                 "-shortest", plain.path])
        try run(["-display_rotation", "-90", "-i", plain.path, "-c", "copy", rotated.path])
        return rotated
    }

    static func frame(_ url: URL, at seconds: Double) async throws -> CGImage {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return try await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    /// RGBA8 pixels of `image` at its own size, top-left origin.
    static func rgba(_ image: CGImage) -> (pixels: [UInt8], width: Int, height: Int) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (px, w, h)
    }

    static func gray(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: width * height)
        px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return px
    }

    /// Mean absolute difference (0–255) of two images downscaled to the same small grayscale grid.
    static func meanAbsDiff(_ a: CGImage, _ b: CGImage, width: Int = 36, height: Int = 64) -> Double {
        let ga = gray(a, width: width, height: height), gb = gray(b, width: width, height: height)
        let sum = zip(ga, gb).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(sum) / Double(ga.count)
    }

    static func meanLuma(_ image: CGImage) -> Double {
        let g = gray(image, width: 32, height: 32)
        return Double(g.reduce(0) { $0 + Int($1) }) / Double(g.count)
    }

    static func videoInfo(_ url: URL) async throws -> (size: CGSize, duration: Double, hasAudio: Bool) {
        let asset = AVURLAsset(url: url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (natural, transform, range) = try await video.load(.naturalSize, .preferredTransform, .timeRange)
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        return (CGSize(width: abs(rect.width), height: abs(rect.height)), range.duration.seconds, !audio.isEmpty)
    }
}

/// Solid red caption: a 20×10 bitmap drawn scaled into the 40×20 frame at (70, 214) (center (90, 224), top-left
/// origin), which also checks that the compositor scales images into their frames.
struct RedCaptionProvider: LayerProvider {
    var stills: [String: OverlayImage] = [:]

    func caption(index: Int, text: String, canvas: CGSize) -> OverlayImage? {
        guard let ctx = CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        guard let image = ctx.makeImage() else { return nil }
        return OverlayImage(image: image, frame: CGRect(x: 70, y: 214, width: 40, height: 20))
    }

    func still(cutawayID: String, canvas: CGSize) -> OverlayImage? { stills[cutawayID] }
}

@Suite(.heavyMedia) struct RenderExportTests {
    @Test(.enabled(if: renderHasFFmpeg))
    func exportsRotatedSyntheticClip() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try RenderTestSupport.makeRotatedSource(in: dir)
        let timeline = RenderTimeline(
            width: 180, height: 320, fps: 30,
            segments: [
                .init(sourceId: "a", sourceIn: 0.5, sourceOut: 1.5, outputStart: 0),
                .init(sourceId: "a", sourceIn: 2.5, sourceOut: 3.5, outputStart: 1.0),
            ],
            captions: [.init(text: "hello", start: 0.1, end: 0.9)])
        let renderID = UUID()
        OverlayRegistry.register(RedCaptionProvider(), for: renderID)
        defer { OverlayRegistry.unregister(renderID) }

        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: renderID)
        #expect(built.renderSize == CGSize(width: 180, height: 320))
        #expect(built.audioChannels == 1)
        let out = dir.appendingPathComponent("out.mp4")
        await #expect(throws: RenderError.self, "a folder is never replaced by the video") {
            _ = try await Exporter.export(built: built, timeline: timeline, to: dir, preset: .preview, audio: .default, progress: nil)
        }
        #expect(FileManager.default.fileExists(atPath: source.path))
        let report = try await Exporter.export(built: built, timeline: timeline, to: out, preset: .preview,
                                               audio: .default, progress: nil)

        #expect(FileManager.default.fileExists(atPath: out.path))
        let info = try await RenderTestSupport.videoInfo(out)
        #expect(abs(info.duration - 2.0) <= 1.0 / 30 + 1e-6, "duration \(info.duration)")
        #expect(info.size == CGSize(width: 180, height: 320))
        #expect(info.hasAudio)
        let lin = try #require(report.loudnessIn), lout = try #require(report.loudnessOut)
        #expect(abs(lin.integratedLUFS - -33) < 1.5, "in \(lin)")
        #expect(abs(lout.integratedLUFS - -14) <= 1, "out \(lout), gain \(report.gainDB)")
        #expect(lout.truePeakDBTP <= -0.5, "tp \(lout.truePeakDBTP)")

        // Caption: 40×20 centered horizontally, vertical center at 0.70 × 320 = 224 from the top.
        let f02 = try await RenderTestSupport.frame(out, at: 0.2)
        #expect(f02.width == 180 && f02.height == 320)
        let (px, w, _) = RenderTestSupport.rgba(f02)
        for (x, y) in [(90, 224), (75, 217), (105, 231)] {
            let i = (y * w + x) * 4
            #expect(px[i] > 190 && px[i + 1] < 70 && px[i + 2] < 70, "(\(x),\(y)) = \(px[i]),\(px[i + 1]),\(px[i + 2])")
        }
        #expect(RenderTestSupport.meanLuma(f02) > 30)

        // Rotation applied once + segment mapping: output frames match the source's upright frames.
        let s07 = try await RenderTestSupport.frame(source, at: 0.7)
        #expect(RenderTestSupport.meanAbsDiff(f02, s07) < 8)
        let f12 = try await RenderTestSupport.frame(out, at: 1.2)
        let s27 = try await RenderTestSupport.frame(source, at: 2.7)
        let d = RenderTestSupport.meanAbsDiff(f12, s27)
        #expect(d < 8, "segment 2 diff \(d)")
        print("render synthetic: dur \(info.duration) in \(lin.integratedLUFS) out \(lout.integratedLUFS)/\(lout.truePeakDBTP) "
              + "gain \(report.gainDB) diff02 \(RenderTestSupport.meanAbsDiff(f02, s07)) diff12 \(d)")
        let (px12, w12, _) = RenderTestSupport.rgba(f12)
        let j = (224 * w12 + 90) * 4
        #expect(!(px12[j] > 190 && px12[j + 1] < 70 && px12[j + 2] < 70), "caption still visible after its end")
    }

    @Test func gainRuleNeverAttenuates() {
        let loud = Loudness(integratedLUFS: -10, truePeakDBTP: 0, samplePeakDBFS: -0.5)
        #expect(GainRule.gainDB(measured: loud, target: .default) == 0)
        let quiet = Loudness(integratedLUFS: -30, truePeakDBTP: -20, samplePeakDBFS: -20)
        #expect(GainRule.gainDB(measured: quiet, target: .default) == 16)
        let silent = Loudness(integratedLUFS: -70, truePeakDBTP: -144, samplePeakDBFS: -144)
        #expect(GainRule.gainDB(measured: silent, target: .default) == 0)
    }

    @Test func aChosenLoudnessAlsoTurnsDown() {
        let loud = Loudness(integratedLUFS: -10, truePeakDBTP: 0, samplePeakDBFS: -0.5)
        #expect(GainRule.gainDB(measured: loud, target: AudioTarget(integratedLUFS: -18, turnsDown: true)) == -8)
        let silent = Loudness(integratedLUFS: -70, truePeakDBTP: -144, samplePeakDBFS: -144)
        #expect(GainRule.gainDB(measured: silent, target: AudioTarget(integratedLUFS: -18, turnsDown: true)) == 0)
    }

    @Test func missingSourceThrows() async {
        let timeline = RenderTimeline(width: 180, height: 320, fps: 30,
                                      segments: [.init(sourceId: "x", sourceIn: 0, sourceOut: 1, outputStart: 0)],
                                      captions: [])
        do {
            _ = try await CompositionBuilder.build(timeline: timeline, sources: [:], renderID: UUID())
            Issue.record("expected throw")
        } catch {
            #expect(error == .missingSource(id: "x"))
        }
    }
}
