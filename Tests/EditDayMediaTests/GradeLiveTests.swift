import AVFoundation
import CoreImage
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

@MainActor @Suite struct GradeLiveTests {
    /// A paused player shows a new grade without a rebuilt composition: this is what makes dragging a slider live.
    @Test func pausedPlayerRedrawsWithANewGrade() async throws {
        let video = try CutawayRenderTests.fixture("rotated", "mp4")
        var timeline = RenderTimeline(width: 270, height: 480, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)], captions: [])
        timeline.segments[0].cutID = "c1"
        let id = UUID()
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": video], renderID: id)
        let frames = Frames()
        FrameTap.set(for: id) { frame in frames.add(FrameMeasure(rgba: frame.rgba)?.mid ?? -1) }
        defer { FrameTap.remove(id); LiveGrades.remove(id) }
        let item = AVPlayerItem(asset: built.composition)
        item.videoComposition = built.videoComposition
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        let player = AVPlayer(playerItem: item)
        _ = await player.seek(to: CMTime(value: 1, timescale: 2), toleranceBefore: .zero, toleranceAfter: .zero)
        try await frames.wait(for: 1)
        let plain = try #require(frames.last)

        timeline.grade = ColorAdjust(exposure: -2)
        var times: [Duration] = []
        for step in 0..<6 {
            try await Task.sleep(for: .milliseconds(100))
            timeline.grade = ColorAdjust(exposure: -2 + Double(step) * 0.1)
            let count = frames.count, start = ContinuousClock.now
            LiveGrades.set(GradeSet(timeline), for: id)
            item.videoComposition = item.videoComposition.map(CompositionBuilder.renewed)
            try await frames.wait(for: count + 1)
            times.append(start.duration(to: .now))
        }
        print("grade redraw:", times.sorted())
        #expect(try #require(frames.last) < plain - 0.02)
        // The quickest says what a redraw costs; the others also what else the Mac was doing. Building anew is slow every time.
        #expect(try #require(times.min()) < .milliseconds(400))
    }

    @Test func liveGradeReplacesTheBakedOneAndExportsNeverSeeIt() {
        var timeline = RenderTimeline(width: 10, height: 10, fps: 30, segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)], captions: [])
        timeline.segments[0].cutID = "c1"
        timeline.segments[0].adjust = ColorAdjust(exposure: 1)
        timeline.cutaways = [.init(id: "c1", kind: "photo", asset: "x", outputStart: 0, outputEnd: 1)]
        let set = GradeSet(timeline)
        #expect(set.clips["V1:c1"] != nil && set.clips["c1"] == nil && set.video == nil)
        #expect(LiveGrades.current(UUID()) == nil)
    }

    /// The cut and the cutaway share an id here, and must still be told apart.
    @Test func theVideoGradeIsDrawnOnlyWhereItIsWanted() throws {
        var timeline = RenderTimeline(width: 32, height: 32, fps: 30, segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)], captions: [])
        timeline.segments[0].cutID = "c1"
        timeline.cutaways = ["c1": "video", "p": "photo", "m": "motion"].map { .init(id: $0.key, kind: $0.value, asset: "x", outputStart: 0, outputEnd: 1) }
        timeline.grade = ColorAdjust(exposure: -2)
        #expect(GradeSet(timeline).withoutVideo == ["p", "m"])
        timeline.segments[0].videoGrade = false
        for i in timeline.cutaways.indices { timeline.cutaways[i].videoGrade = true }
        let set = GradeSet(timeline), rect = CGRect(x: 0, y: 0, width: 32, height: 32)
        #expect(set.withoutVideo == ["V1:c1", "m"])
        let grey = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: rect)
        func level(_ id: String) throws -> Int {
            Int(try #require(GradeRenderer.pixels(of: EditDayCompositor.graded(grey, by: set, of: id, canvas: rect.size), extent: rect, width: 32)).rgba[0])
        }
        #expect(try abs(level("V1:c1") - 128) <= 2 && level("c1") < 110)
    }

    /// The last frame of a scrub comes right after the one before it, and is the one the scopes must show.
    @Test func theLastFrameReachesTheScopes() async throws {
        let id = UUID(), frames = Frames(), size = CGSize(width: 64, height: 64)
        FrameTap.set(for: id) { frame in frames.add(Double(frame.rgba[0]) / 255) }
        defer { FrameTap.remove(id) }
        for grey in [0.2, 0.4, 0.8] {
            let image = CIImage(color: CIColor(red: grey, green: grey, blue: grey)).cropped(to: CGRect(origin: .zero, size: size))
            FrameTap.take(image, renderID: id, canvas: size)
        }
        try await frames.wait(for: 2)
        try await Task.sleep(for: .milliseconds(300))
        let last = try #require(frames.last)
        #expect(frames.count <= 3 && abs(last - 0.8) < 0.02)
    }

    /// A lifted black must not fill the see-through parts of a logo.
    @Test func gradesKeepTransparency() throws {
        var grade = ColorAdjust()
        grade.lift.level = 1; grade.vignette = 1
        let stage = try #require(GradeStage.make(grade))
        let rect = CGRect(x: 0, y: 0, width: 32, height: 32)
        let clear = stage.draw(CIImage(color: .clear).cropped(to: rect), unit: 1)
        let frame = try #require(GradeRenderer.pixels(of: clear, extent: rect, width: 32))
        #expect(frame.rgba.allSatisfy { $0 == 0 })
    }

    @Test func cubeBakesFastEnoughToDrag() {
        var grade = ColorAdjust(exposure: 0.3, contrast: 0.2, saturation: 0.1)
        grade.look = ColorLook.builtIn[1].applied()
        _ = GradeMath.cube(grade)
        let start = ContinuousClock.now
        for i in 0..<10 { grade.exposure = Double(i) / 20; _ = GradeMath.cube(grade) }
        let each = start.duration(to: .now) / 10
        print("cube bake:", each)
        #expect(each < .milliseconds(200))
    }
}

private final class Frames: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.withLock { values.append(v) } }
    var count: Int { lock.withLock { values.count } }
    var last: Double? { lock.withLock { values.last } }
    func wait(for n: Int) async throws {
        for _ in 0..<600 where count < n { try await Task.sleep(for: .milliseconds(5)) }
        try #require(count >= n)
    }
}
