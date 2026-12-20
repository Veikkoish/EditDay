import AVFoundation
import CoreImage
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

@Suite struct ZoomKeyframeRenderTests {
    @Test func instructionMapsRetimedClip() async throws {
        let video = try CutawayRenderTests.fixture("rotated", "mp4")
        let keys = [ZoomKeyframe(sourceTime: 0, scale: 1, interpolation: .linear),
                    ZoomKeyframe(sourceTime: 1, scale: 3)]
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0, cropMode: "center",
                  includeAudio: nil, speed: 2, zoomKeyframes: keys)
        ], captions: [])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": video], renderID: UUID())
        let instruction = try #require(built.videoComposition.instructions.first as? EditDayInstruction)
        #expect(abs(instruction.zoom(at: CMTime(seconds: 0.25, preferredTimescale: 30000)) - 2) < 1e-6)
    }

    @Test func cutawaySplitsKeepTheOriginalZoomOrigin() throws {
        let keys = [ZoomKeyframe(sourceTime: 10, scale: 1, interpolation: .linear),
                    ZoomKeyframe(sourceTime: 12, scale: 3)]
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 10, sourceOut: 12, outputStart: 5, cropMode: "center",
                  includeAudio: nil, speed: 2, zoomKeyframes: keys)
        ], captions: [])
        func time(_ seconds: Double) -> CMTime { CompositionBuilder.time(seconds) }
        let layer = CutawayLayer(id: "g", source: .still, start: time(5.2), end: time(5.4),
                                 slowPush: false, box: .full)
        let placed = CompositionBuilder.placements(timeline.segments)
        let instructions = CompositionBuilder.makeInstructions(timeline: timeline, placed: placed, sources: [:],
            cutaways: [layer], total: time(6), renderID: UUID())
        let piece = try #require(instructions.first { $0.timeRange.containsTime(time(5.3)) })
        #expect(abs(piece.zoom(at: time(5.3)) - 1.6) < 1e-6)
    }

    @Test func centeredZoomMovesImageEdges() {
        let canvas = CGSize(width: 100, height: 80)
        let image = CIImage(color: .red).cropped(to: CGRect(x: 40, y: 30, width: 20, height: 20))
        let zoomed = EditDayCompositor.zoom(image, scale: 2, canvas: canvas)
        #expect(zoomed.extent == CGRect(x: 30, y: 20, width: 40, height: 40))
    }
}

@Suite struct OverlayKeyframeRenderTests {
    @Test func layerSamplesOriginalLocalTime() {
        let start = CMTime(seconds: 10, preferredTimescale: 30000)
        let keys = [OverlayKeyframe(time: 0, transform: .init(), interpolation: .linear),
                    OverlayKeyframe(time: 4, transform: .init(x: 1, opacity: 0))]
        let layer = CutawayLayer(id: "g", source: .still, start: start,
            end: CMTime(seconds: 12, preferredTimescale: 30000), slowPush: false, box: .full,
            mediaOffset: 2, transformKeyframes: keys)
        let value = layer.transform(at: CMTime(seconds: 11, preferredTimescale: 30000))
        #expect(abs(value.x - 0.75) < 1e-6)
        #expect(abs(value.opacity - 0.25) < 1e-6)
    }
}
