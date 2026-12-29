import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// A split only divides a clip: no frame of the video may look different, whatever is set on the clip.
@Suite(.heavyMedia) struct SplitPixelTests {
    static let camera = [CameraKeyframe(time: 0, view: CameraView(zoom: 1), interpolation: .smooth),
                         CameraKeyframe(time: 2, view: CameraView(zoom: 2.5), interpolation: .hold)]

    @Test(.enabled(if: hasFFmpeg), arguments: ["plain", "camera", "transform", "push", "fades", "photo", "marks", "animated"])
    func splittingChangesNoFrame(_ kind: String) async throws {
        let f = try SessionFixture(video: true)
        defer { withExtendedLifetime(f) {} }
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try TimelineE2EProject.writePNG(to: f.dir.appendingPathComponent("assets/p.png"))
        try f.store.mutate(command: "test") { p in
            var a = Cut(id: "c1", source: "a", in: 0.5, out: 2.5), b = Cut(id: "c2", source: "a", in: 3, out: 5)
            a.zoomKeyframes = [ZoomKeyframe(sourceTime: 0.6, scale: 1), ZoomKeyframe(sourceTime: 2.2, scale: 2)]
            b.speed = 0.5
            b.adjust = ColorAdjust(exposure: 0.3)
            p.cuts = [a, b]
            let photo = kind == "photo"
            var c = Cutaway(id: "k1", start: .t(1), end: .t(2), kind: photo ? .photo : .video,
                            asset: photo ? "assets/p.png" : p.sources[0].path, params: photo ? nil : .object(["in": .number(1)]))
            c.lane = -1
            c.manualRange = 1...4
            c.mediaOffset = 0.3
            c.adjust = ColorAdjust(exposure: -0.2)
            switch kind {
            case "camera": c.camera = Self.camera
            case "transform": c.transformKeyframes = [OverlayKeyframe(time: 0.5, transform: .init(x: 0)), OverlayKeyframe(time: 2.5, transform: .init(x: 0.3, scale: 0.6))]
            case "push", "photo": c.motion = "slow-push"
            case "fades": c.fades = ClipFades(fadeIn: 1, fadeOut: 1)
            case "animated": (c.animateIn, c.animateOut) = (OverlayAnimation(.slide, seconds: 1), OverlayAnimation(.pop, seconds: 1))
            case "marks":
                c.camera = Self.camera
                c.highlights = [PictureHighlight(id: "m1", rect: NormalizedRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2), start: 0.6, end: 2.4)]
            default: break
            }
            p.cutaways = [c]
            return "setup"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.content
        for (target, frame) in [(PrecisionTarget.picture("c1"), 31), (.picture("c2"), 121), (.graphic("k1"), 70)] {
            try await session.applyPrecision(.split(target, frame), base: EditBase(await session.snapshot))
        }
        let after = await session.content
        #expect(after.timeline.segments.count == 4 && after.timeline.cutaways.count == 2)
        for frame in [10, 30, 31, 32, 45, 69, 70, 71, 90, 118, 120, 121, 122, 150] {
            let t = (Double(frame) + 0.5) / after.timeline.fps
            let old = try await StillFrame.image(content: before, atOutput: t), new = try await StillFrame.image(content: after, atOutput: t)
            #expect(ReverseClipsTests.difference(old, new) < 0.2, "\(kind), frame \(frame)")
        }
    }
}
