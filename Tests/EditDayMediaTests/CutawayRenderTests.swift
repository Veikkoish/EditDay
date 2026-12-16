import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import ImageIO
import Testing
@testable import EditDayMedia

/// A/B roll: still cutaway with slow push, muted video cutaway (clamped to the asset), missing asset, caption on top,
/// and export vs. image-generator frames through the same layers.
@Suite struct CutawayRenderTests {
    static let canvas = CGSize(width: 180, height: 320)

    static func fixture(_ name: String, _ ext: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    }

    /// Source `a` (4 s, testsrc2, −30 dBFS tone) cut to output 0–3 s; caption over everything; cutaways:
    /// photo 0.5–1.5 (slow push), missing photo 1.6–1.9, video 2.0–3.0 from 0.2 s of the 1 s fixture (ends at 2.8).
    static func timeline() -> RenderTimeline {
        RenderTimeline(
            width: 180, height: 320, fps: 30,
            segments: [.init(sourceId: "a", sourceIn: 0.5, sourceOut: 3.5, outputStart: 0)],
            captions: [.init(text: "hi", start: 0, end: 3)],
            cutaways: [
                .init(id: "c1", kind: "photo", asset: "still64.png", outputStart: 0.5, outputEnd: 1.5,
                      motion: "slow-push"),
                .init(id: "c3", kind: "photo", asset: "missing.png", outputStart: 1.6, outputEnd: 1.9),
                .init(id: "c2", kind: "video", asset: "rotated.mp4", outputStart: 2.0, outputEnd: 3.0, assetIn: 0.2),
            ])
    }

    static func provider() throws -> RedCaptionProvider {
        let url = try fixture("still64", "png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let r = SafeArea.coverRect(imageAspect: 1, box: .full, canvasAspect: canvas.width / canvas.height)
        let frame = CGRect(x: r.x * canvas.width, y: r.y * canvas.height,
                           width: r.width * canvas.width, height: r.height * canvas.height)
        return RedCaptionProvider(stills: ["c1": OverlayImage(image: image, frame: frame)])
    }

    static func assets(missing dir: URL) throws -> [String: URL] {
        ["c1": try fixture("still64", "png"), "c2": try fixture("rotated", "mp4"),
         "c3": dir.appendingPathComponent("missing.png")]
    }

    static func isWhite(_ p: [UInt8], _ i: Int) -> Bool { p[i] > 200 && p[i + 1] > 200 && p[i + 2] > 200 }
    static func isBlue(_ p: [UInt8], _ i: Int) -> Bool { p[i + 2] > 140 && p[i] < 90 }
    static func isRed(_ p: [UInt8], _ i: Int) -> Bool { p[i] > 190 && p[i + 1] < 70 && p[i + 2] < 70 }

    static func whiteRows(_ image: CGImage, x: Int) -> Int {
        let (px, w, h) = RenderTestSupport.rgba(image)
        return (0..<h).filter { isWhite(px, ($0 * w + x) * 4) }.count
    }

    @Test func unreadablePhotoAndTooShortVideoAreSkipped() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let garbage = dir.appendingPathComponent("garbage.png")
        try Data("not an image".utf8).write(to: garbage)
        let video = try Self.fixture("rotated", "mp4")
        #expect(CompositionBuilder.isReadableStill(try Self.fixture("still64", "png")))
        let timeline = RenderTimeline(
            width: 180, height: 320, fps: 30,
            segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)], captions: [],
            cutaways: [.init(id: "p", kind: "photo", asset: "garbage.png", outputStart: 0, outputEnd: 0.6),
                       .init(id: "v", kind: "video", asset: "x.mp4", outputStart: 0.6, outputEnd: 1, assetIn: 0.8)])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": video],
                                                       cutawayAssets: ["p": garbage, "v": video], renderID: UUID())
        #expect(built.cutawayNotes == ["cutaway p skipped: photo unreadable",
                                       "cutaway v skipped: shorter than 0.5 s after clamping to the asset"])
        #expect(built.videoTracks.count == 1)
    }

    @Test func instructionsSplitAtCutawayBounds() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try Self.fixture("rotated", "mp4")
        let timeline = RenderTimeline(
            width: 180, height: 320, fps: 30,
            segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)], captions: [],
            cutaways: [.init(id: "v", kind: "video", asset: "x.mp4", outputStart: 0.25, outputEnd: 2, assetIn: 0.5),
                       .init(id: "m", kind: "motion", asset: "y.mov", outputStart: 0.8, outputEnd: 0.9)])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
                                                       cutawayAssets: ["v": source, "m": source], renderID: UUID())
        let instructions = built.videoComposition.instructions.compactMap { $0 as? EditDayInstruction }
        // [0, .25) A; [.25, .75) A + video (clamped: 0.5 s of asset left); [.75, 1) A.
        #expect(instructions.map { $0.timeRange.start.seconds } == [0, 0.25, 0.75])
        #expect(instructions.map { $0.cutaway?.id } == [nil, "v", nil])
        #expect(instructions[1].requiredSourceTrackIDs?.count == 2)
        #expect(built.videoTracks.count == 2 && built.audioTracks.count == 1)
        #expect(built.composition.tracks(withMediaType: .audio).count == 1)
        #expect(built.duration == CMTime(value: 30_000, timescale: 30_000))
        #expect(built.cutawayNotes.count == 1 && built.cutawayNotes[0].hasPrefix("cutaway m "))
    }

    @Test(.enabled(if: renderHasFFmpeg))
    func rendersCutawaysUnderCaptions() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try RenderTestSupport.makeRotatedSource(in: dir)
        let timeline = Self.timeline()
        let renderID = UUID()
        OverlayRegistry.register(try Self.provider(), for: renderID)
        defer { OverlayRegistry.unregister(renderID) }
        let assets = try Self.assets(missing: dir)

        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
                                                       cutawayAssets: assets, renderID: renderID)
        // Muted: the video cutaway adds a video track and no audio track.
        #expect(built.videoTracks.count == 2 && built.audioTracks.count == 1)
        #expect(built.composition.tracks(withMediaType: .audio).count == 1)
        #expect(built.cutawayNotes == ["cutaway c3 skipped: asset missing (missing.png)"])
        let out = dir.appendingPathComponent("out.mp4")
        let report = try await Exporter.export(built: built, timeline: timeline, to: out, preset: .preview,
                                               audio: .default, progress: nil)
        let lin = try #require(report.loudnessIn)
        #expect(abs(lin.integratedLUFS - -33) < 1.5, "cutaway audio leaked: \(lin)")
        #expect(abs(try await RenderTestSupport.videoInfo(out).duration - 3) <= 1.0 / 30 + 1e-6)

        // A roll before the first cutaway.
        let f025 = try await RenderTestSupport.frame(out, at: 0.25)
        #expect(RenderTestSupport.meanAbsDiff(f025, try await RenderTestSupport.frame(source, at: 0.75)) < 8)

        // Still: cover-fit (no bars), white square centered, caption on top.
        let f10 = try await RenderTestSupport.frame(out, at: 1.0)
        let (px, w, _) = RenderTestSupport.rgba(f10)
        for (x, y) in [(5, 5), (175, 5), (5, 315), (175, 315)] {
            #expect(Self.isBlue(px, (y * w + x) * 4), "corner (\(x),\(y)) not blue")
        }
        #expect(Self.isWhite(px, (120 * w + 90) * 4))
        #expect(Self.isRed(px, (224 * w + 90) * 4), "caption not on top of the cutaway")

        // Slow push: the white square (≈160 px tall at 1.00×) grows by ≈6 px towards 1.04×.
        let early = Self.whiteRows(try await RenderTestSupport.frame(out, at: 0.55), x: 90)
        let late = Self.whiteRows(try await RenderTestSupport.frame(out, at: 1.45), x: 90)
        #expect(late - early >= 3 && late - early <= 9, "push \(early) → \(late)")

        // Missing asset: A shows through.
        let f175 = try await RenderTestSupport.frame(out, at: 1.75)
        #expect(RenderTestSupport.meanAbsDiff(f175, try await RenderTestSupport.frame(source, at: 2.25)) < 8)

        // Video cutaway: fixture frame 0.2 + 0.4 s, upright; caption still on top; A again after the clamp (2.8 s).
        let fixture = try Self.fixture("rotated", "mp4")
        let f24 = try await RenderTestSupport.frame(out, at: 2.4)
        let dB = RenderTestSupport.meanAbsDiff(f24, try await RenderTestSupport.frame(fixture, at: 0.6))
        let dA = RenderTestSupport.meanAbsDiff(f24, try await RenderTestSupport.frame(source, at: 2.9))
        #expect(dB < 12 && dA > dB, "video cutaway diff \(dB) vs A \(dA)")
        let (px24, w24, _) = RenderTestSupport.rgba(f24)
        #expect(Self.isRed(px24, (224 * w24 + 90) * 4))
        let f29 = try await RenderTestSupport.frame(out, at: 2.9)
        #expect(RenderTestSupport.meanAbsDiff(f29, try await RenderTestSupport.frame(source, at: 3.4)) < 8)

        // Same layers in the player/still path: image-generator frames match the export.
        let again = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
                                                       cutawayAssets: assets, renderID: renderID)
        let generator = AVAssetImageGenerator(asset: again.composition)
        generator.videoComposition = again.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for (t, exported) in [(1.0, f10), (2.4, f24)] {
            let still = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
            let d = RenderTestSupport.meanAbsDiff(still, exported)
            #expect(d < 6, "still vs export at \(t): \(d)")
        }
    }
}
