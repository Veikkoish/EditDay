import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Phase 6 A2 regression: an HEVC-with-alpha piece (`Fixtures/alpha64.mov`) as a `kind: "motion"` cutaway over the
/// `rotated.mp4` talent, at full size (64×64) and at half size (32×32, the preview resample).
@Suite(.heavyMedia, .serialized) struct MotionAlphaCompositingTests {
    typealias Img = MotionSpikeCompositorTests.Img

    static func fixture(_ name: String, _ ext: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    }

    static func frame(cutaway: RenderTimeline.Cutaway?, assets: [String: URL], size: Int, at t: Double)
        async throws -> (Img, BuiltComposition)
    {
        let timeline = RenderTimeline(
            width: 64, height: 64, fps: 30, segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)],
            captions: [], cutaways: cutaway.map { [$0] } ?? [])
        let built = try await CompositionBuilder.build(
            timeline: timeline, sources: ["a": try fixture("rotated", "mp4")], cutawayAssets: assets,
            renderSize: CGSize(width: size, height: size), renderID: UUID())
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
        return (MotionSpikeCompositorTests.pixels(image), built)
    }

    static func cutawayAlpha(_ built: BuiltComposition) -> CutawayLayer.AlphaMode? {
        for case let i as EditDayInstruction in built.videoComposition.instructions {
            if case .video(_, _, _, let alpha)? = i.cutaway?.source { return alpha }
        }
        return nil
    }

    @Test func alphaFixtureReadsBackPremultiplied() async throws {
        let url = try Self.fixture("alpha64", "mov")
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let format = try await track.load(.formatDescriptions).first
        #expect(CompositionBuilder.alphaMode(format) == .premultiplied)
        let img = try await MotionSpikeCompositorTests.overlayFrame(url, index: 5, half: false)
        for (x, y, want) in [(8, 8, [0, 0, 0, 0]), (56, 8, [255, 255, 255, 255]), (32, 32, [128, 0, 0, 128])] {
            let got = (0..<4).map { img.at(x, y, $0) }
            #expect(zip(got, want).allSatisfy { abs($0 - $1) <= 4 }, "(\(x),\(y)) \(got) want \(want)")
        }
    }

    @Test(arguments: [64, 32])
    func motionCutawayCompositesSourceOver(size: Int) async throws {
        let alpha = try Self.fixture("alpha64", "mov")
        let cutaway = RenderTimeline.Cutaway(id: "m", kind: "motion", asset: "alpha64.mov", outputStart: 0,
                                             outputEnd: 1, assetIn: 0.4)
        let t = 0.3
        let (out, built) = try await Self.frame(cutaway: cutaway, assets: ["m": alpha], size: size, at: t)
        let (talent, _) = try await Self.frame(cutaway: nil, assets: [:], size: size, at: t)
        #expect(built.cutawayNotes.isEmpty, "\(built.cutawayNotes)")
        #expect(Self.cutawayAlpha(built) == .premultiplied)
        let s = 64 / size
        func check(_ xs: Range<Int>, _ ys: Range<Int>, _ name: String, tol: Int, _ want: (Int, Int, Int) -> Int) {
            var worst = 0
            for y in ys.map({ $0 / s }) { for x in xs.map({ $0 / s }) { for c in 0..<3 {
                worst = max(worst, abs(out.at(x, y, c) - want(x, y, c)))
            } } }
            #expect(worst <= tol, "\(name) at \(size)px: max error \(worst)")
        }
        // Interiors only (4:2:0 chroma and the 0.5× resample blur the edges).
        check(4..<20, 4..<56, "transparent half", tol: 2) { x, y, c in talent.at(x, y, c) }
        check(44..<60, 4..<20, "white half", tol: 2) { _, _, _ in 255 }
        check(44..<60, 44..<60, "white half (bottom)", tol: 2) { _, _, _ in 255 }
        check(28..<36, 28..<36, "50 % red square", tol: 4) { x, y, c in
            let src: Double = c == 0 ? 128 : 0
            let dst = Double(talent.at(x, y, c))
            return Int((src + dst * (1 - 128.0 / 255)).rounded())
        }
    }

    /// No regression: an opaque video cutaway is `.none` and covers the talent completely.
    @Test func opaqueVideoCutawayStaysOpaque() async throws {
        let video = try Self.fixture("rotated", "mp4")
        let cutaway = RenderTimeline.Cutaway(id: "v", kind: "video", asset: "x.mp4", outputStart: 0, outputEnd: 1,
                                             assetIn: 0.4)
        let (out, built) = try await Self.frame(cutaway: cutaway, assets: ["v": video], size: 64, at: 0.2)
        let (talent, _) = try await Self.frame(cutaway: nil, assets: [:], size: 64, at: 0.6)
        #expect(Self.cutawayAlpha(built) == CutawayLayer.AlphaMode.none)
        var diff = 0
        for i in stride(from: 0, to: out.px.count, by: 4) { for c in 0..<3 { diff = max(diff, abs(Int(out.px[i + c]) - Int(talent.px[i + c]))) } }
        #expect(diff <= 12, "video cutaway at 0.2 s (asset 0.6 s) vs talent at 0.6 s: max diff \(diff)")
    }
}
