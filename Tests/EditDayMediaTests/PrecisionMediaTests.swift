import AVFoundation
import EditDayCore
import Testing
@testable import EditDayMedia

@Suite(.heavyMedia) struct PrecisionMediaTests {
    @Test func continuousToneAndRealJoin() async throws {
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        var timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: (0..<30).map { i in
            .init(sourceId: "a", sourceIn: Double(i) / 30, sourceOut: Double(i + 1) / 30, outputStart: Double(i) / 30)
        }, captions: [], cutaways: [])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: UUID())
        #expect(built.duration.seconds == 1)
        #expect(built.joinRanges.count == 1)
        var samples = try await AudioPass.read(built, frames: 48000)
        let middle = Array(samples[23800..<24200])
        #expect(middle.contains { abs($0) > 0.01 })
        AudioPass.applyJoinFades(&samples, channels: built.audioChannels,
                                 ranges: built.joinRanges.map { $0.start.seconds..<$0.end.seconds })
        #expect(Array(samples[23800..<24200]) == middle)
        timeline.segments[0].sourceIn += 0.01
        let placed = CompositionBuilder.placements(timeline.segments)
        #expect(CompositionBuilder.continuousRuns(timeline.segments, placed: placed).count == 2)
    }

    @Test func manualOneFrameOffsetAndStacking() async throws {
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        let top = RenderTimeline.Cutaway(id: "top", kind: "video", asset: "x", outputStart: 0,
                                         outputEnd: 1.0 / 30, lane: 1, mediaOffset: 1.6, isManual: true)
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0),
        ], captions: [], cutaways: [
            .init(id: "bottom", kind: "video", asset: "x", outputStart: 0, outputEnd: 1), top,
        ])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
            cutawayAssets: ["bottom": source, "top": source], renderID: UUID())
        let first = try #require(built.videoComposition.instructions.first as? EditDayInstruction)
        #expect(first.cutaways.map(\.id) == ["bottom", "top"])
        #expect(first.requiredSourceTrackIDs?.count == 3)
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: .zero).image
        let actual = MotionSpikeCompositorTests.pixels(image)
        let (expected, _) = try await MotionAlphaCompositingTests.frame(cutaway: nil, assets: [:], size: 64, at: 0.6)
        #expect(actual.px == expected.px)
    }
}
