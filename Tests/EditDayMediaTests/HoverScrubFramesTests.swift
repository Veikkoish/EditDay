import CoreGraphics
import Foundation
import Testing
@testable import EditDayMedia

@Suite struct HoverScrubFramesTests {
    private static func image(_ side: Int) -> CGImage? {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }

    @Test func planSamplesFourPerSecondUpToCap() {
        #expect(HoverScrubPlan(duration: 10).times.count == 40)
        #expect(HoverScrubPlan(duration: 600).times.count == 120)
        #expect(HoverScrubPlan(duration: 0.1).times.count == 1)
        #expect(HoverScrubPlan(duration: 0).times.isEmpty)
        #expect(HoverScrubPlan(duration: .nan).times.isEmpty)
        let plan = HoverScrubPlan(duration: 10)
        #expect(plan.times.first == 0)
        #expect(plan.times.last.map { $0 < 10 } == true)
        #expect(zip(plan.times, plan.times.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func hoverFractionMapsLeftToStartAndRightToEnd() {
        let plan = HoverScrubPlan(duration: 10)
        #expect(plan.index(at: 0) == 0)
        #expect(plan.index(at: -1) == 0)
        #expect(plan.index(at: 1) == 39)
        #expect(plan.index(at: 2) == 39)
        #expect(plan.index(at: 0.5) == 20)
        #expect(plan.index(at: .nan) == 0)
        #expect(HoverScrubPlan(duration: 0).index(at: 0.5) == nil)
    }

    @Test func passesGoCoarseToFineAndCoverEveryFrameOnce() {
        for duration in [0.1, 1, 10, 600] {
            let plan = HoverScrubPlan(duration: duration)
            let flat = plan.passes.flatMap { $0 }
            #expect(flat.count == plan.times.count)
            #expect(Set(flat) == Set(plan.times.indices))
            #expect(plan.passes.allSatisfy { zip($0, $0.dropFirst()).allSatisfy { $0 < $1 } })
            #expect((plan.passes.first?.count ?? 0) <= 8)
        }
    }

    @Test func stripFallsBackToNearestDecodedFrame() throws {
        let image = try #require(Self.image(4))
        let other = try #require(Self.image(8))
        let strip = HoverScrubStrip(plan: HoverScrubPlan(duration: 10), frames: [0: image, 32: other])
        #expect(strip.frame(at: 0)?.width == 4)
        #expect(strip.frame(at: 0.95)?.width == 8)
        #expect(strip.frame(at: 0.1)?.width == 4)
        #expect(!strip.isComplete)
        #expect(HoverScrubStrip(plan: HoverScrubPlan(duration: 10)).frame(at: 0.5) == nil)
    }

    @Test func decodesFromFileResumesFromCacheAndEvicts() async throws {
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        let frames = HoverScrubFrames(maxBytes: 1)
        var last: HoverScrubStrip?
        for await strip in await frames.load(source, maxSize: 32) { last = strip }
        let strip = try #require(last)
        #expect(strip.isComplete)
        #expect(strip.frames.count == strip.plan.times.count)
        #expect(strip.frames.values.allSatisfy { max($0.width, $0.height) <= 32 })
        #expect(await frames.cached(source)?.isComplete == true)
        var replays = 0
        for await _ in await frames.load(source, maxSize: 32) { replays += 1 }
        #expect(replays == 1)
        let still = try CutawayRenderTests.fixture("alpha64", "mov")
        for await _ in await frames.load(still, maxSize: 32) {}
        #expect(await frames.cachedURLs() == [still])
        let png = try CutawayRenderTests.fixture("still64", "png")
        var imageYields = 0
        for await _ in await frames.load(png) { imageYields += 1 }
        #expect(imageYields == 0)
    }
}
