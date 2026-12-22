import EditDayCore
import Testing

@Suite struct ReverseOverlayTests {
    /// Shows 2 s from clock time 1, like the second piece of a split clip.
    private func clip() -> Cutaway {
        var c = Cutaway(id: "k", start: .t(0), end: .t(2), kind: .video, asset: "k.mp4")
        c.mediaOffset = 1
        c.transformKeyframes = [OverlayKeyframe(time: 0.5, transform: .init(x: 0)),
                                OverlayKeyframe(time: 1.5, transform: .init(x: 0.4)),
                                OverlayKeyframe(time: 2.5, transform: .init(x: 0.1))]
        c.camera = [CameraKeyframe(time: 1.2, view: CameraView(zoom: 1), interpolation: .smooth),
                    CameraKeyframe(time: 2, view: CameraView(zoom: 3), interpolation: .smooth),
                    CameraKeyframe(time: 3.5, view: CameraView(zoom: 2))]
        c.highlights = [PictureHighlight(id: "m", rect: NormalizedRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), start: 1.5, end: 2),
                        PictureHighlight(id: "late", rect: NormalizedRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), start: 2.2),
                        PictureHighlight(id: "all", rect: NormalizedRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), start: 1)]
        return c
    }

    @Test(arguments: [1.0, 3, 0.25]) func cameraRunsBackwardsAndTransformStays(_ offset: Double) throws {
        let before = clip()
        var after = before
        let tolerance = offset < 1 ? 0.02 : 1e-9  // cut-off eased moves are sampled
        ReverseClip.mirrorTiming(&after, to: offset, duration: 2)
        for t in stride(from: 0.0, through: 2, by: 0.1) {  // seconds into the clip on the timeline
            let zoom = try #require(CameraKeyframe.value(at: offset + t, keys: after.camera ?? [])).zoom
            let mirrored = try #require(CameraKeyframe.value(at: 1 + 2 - t, keys: before.camera ?? [])).zoom
            #expect(abs(zoom - mirrored) < tolerance)
            let x = OverlayKeyframe.value(at: offset + t, keys: after.transformKeyframes ?? []).x
            #expect(abs(x - OverlayKeyframe.value(at: 1 + t, keys: before.transformKeyframes ?? []).x) < tolerance)
        }
        #expect((after.camera ?? []).allSatisfy(\.isValid) && (after.transformKeyframes ?? []).allSatisfy(\.isValid))
    }

    @Test func highlightsCoverTheMirroredTime() throws {
        var c = clip()
        ReverseClip.mirrorTiming(&c, to: 1, duration: 2)
        let marks = try #require(c.highlights)
        #expect(marks[0].start == 2 && marks[0].end == 2.5)
        #expect(marks[1].start == 1 && abs((marks[1].end ?? 0) - 1.8) < 1e-9)  // now on from the start, gone before the end
        #expect(marks[2].start == 1 && marks[2].end == nil)
    }

    @Test func mirroringTwiceGivesTheOverlayBack() {
        var c = clip()
        ReverseClip.mirrorTiming(&c, to: 3, duration: 2)
        ReverseClip.mirrorTiming(&c, to: 1, duration: 2)
        #expect(c.camera?.map(\.view) == clip().camera?.map(\.view))
        #expect(c.camera?.prefix(2).map(\.interpolation) == clip().camera?.prefix(2).map(\.interpolation))
        #expect(zip(c.camera ?? [], clip().camera ?? []).allSatisfy { abs($0.time - $1.time) < 1e-9 })
        #expect(c.transformKeyframes == clip().transformKeyframes)
        for (mark, original) in zip(c.highlights ?? [], clip().highlights ?? []) {
            #expect(abs(mark.start - original.start) < 1e-9)
            #expect((mark.end == nil) == (original.end == nil))
        }
    }

    private func shown(_ c: Cutaway, duration: Double, motion: String? = nil) -> RenderTimeline.Cutaway {
        RenderTimeline.Cutaway(id: "k", kind: "video", asset: "k.mp4", outputStart: 0, outputEnd: duration, motion: motion,
                               mediaOffset: c.mediaOffset, transformKeyframes: c.transformKeyframes, camera: c.camera,
                               highlights: c.highlights)
    }

    @Test func slowPushKeepsItsClockWhereTheFootageAllowsIt() {
        let push = shown(clip(), duration: 2, motion: "slow-push"), plain = shown(clip(), duration: 2)
        #expect(ReverseClip.placement(push, assetIn: 0, offset: 3, period: nil) == (2, 1))
        #expect(ReverseClip.placement(push, assetIn: 0, offset: 0.5, period: nil) == (0, 0.5))
        // Everything else keeps the whole handle for trimming outward.
        #expect(ReverseClip.placement(plain, assetIn: 0, offset: 3, period: nil) == (0, 3))
    }

    @Test func loopedOverlayComesBackAfterTwoTurns() {
        var c = clip()
        c.highlights = nil
        func turn() {
            let item = shown(c, duration: 14)
            let offset = ReverseClip.mirroredOffset(c.mediaOffset, duration: 14, length: 6)
            ReverseClip.mirrorTiming(&c, to: ReverseClip.placement(item, assetIn: 0, offset: offset, period: 6).offset, duration: 14)
        }
        turn()
        #expect(c.mediaOffset == 3)
        turn()
        #expect(c.mediaOffset == 1 && c.transformKeyframes == clip().transformKeyframes)
        #expect(c.camera?.map(\.view) == clip().camera?.map(\.view))
        // A key hidden far behind the start needs one more loop to stay on the clock.
        c.mediaOffset = 5
        c.transformKeyframes = [OverlayKeyframe(time: 0, transform: .init(x: 0.3)), OverlayKeyframe(time: 6, transform: .init())]
        turn()
        #expect(c.mediaOffset == 5 && c.transformKeyframes?.map(\.time) == [0, 6])
    }
}
