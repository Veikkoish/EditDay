import EditDayCore
@testable import EditDayEval
import Testing

@Suite struct GraphicFramesTests {
    func timeline(_ cutaways: [RenderTimeline.Cutaway]) -> RenderTimeline {
        RenderTimeline(width: 1080, height: 1920, fps: 30, segments: [], captions: [], cutaways: cutaways)
    }

    func cutaway(_ id: String, box: NormalizedRect = .full, fit: LayerPlacement.Fit = .cover, transform: OverlayTransform? = nil,
                 keys: [OverlayKeyframe]? = nil) -> RenderTimeline.Cutaway {
        RenderTimeline.Cutaway(id: id, kind: "photo", asset: "a.png", outputStart: 2, outputEnd: 4,
                               placement: LayerPlacement(box: box, fit: fit), transform: transform, transformKeyframes: keys)
    }

    @Test func fullFrameBackgroundIsSkipped() {
        #expect(GraphicFrames.frames(timeline: timeline([cutaway("bg")])).isEmpty)
    }

    @Test func transformMovesAndScalesAboutTheBoxCenter() {
        let r = GraphicFrames.rect(NormalizedRect(x: 0.2, y: 0.4, width: 0.4, height: 0.2), OverlayTransform(x: 0.1, y: -0.1, scale: 0.5))
        #expect(abs(r.x - 0.4) < 1e-9 && abs(r.y - 0.35) < 1e-9 && abs(r.width - 0.2) < 1e-9 && abs(r.height - 0.1) < 1e-9)
    }

    @Test func transformedBackgroundAndKeyframesAreChecked() {
        let moved = cutaway("moved", transform: OverlayTransform(x: 0.2))
        let keyed = cutaway("keyed", keys: [OverlayKeyframe(time: 0, transform: OverlayTransform()),
                                            OverlayKeyframe(time: 1, transform: OverlayTransform(scale: 0.5))])
        let frames = GraphicFrames.frames(timeline: timeline([moved, keyed]))
        #expect(frames.map(\.text) == ["graphic moved", "graphic keyed"])
        #expect(frames[0].start == 2 && abs(frames[0].rect.x - 0.2) < 1e-9)
    }

    /// Where a graphic is on its way in or out is not a place to check: it rests somewhere else.
    @Test func inAndOutAnimationsDoNotCount() {
        var card = cutaway("card", box: NormalizedRect(x: 0.1, y: 0.5, width: 0.8, height: 0.1), fit: .contain, transform: OverlayTransform(y: 0.1))
        let plain = GraphicFrames.frames(timeline: timeline([card]))
        (card.animateIn, card.animateOut) = (OverlayAnimation(.slide, direction: .left), OverlayAnimation(.scale))
        #expect(!plain.isEmpty && GraphicFrames.frames(timeline: timeline([card])) == plain)
    }

    @Test func graphicInTheActionColumnIsFlagged() {
        var p = Platform(id: .tiktok, name: "T", screen: .init(width: 9, height: 19.5), video: .init(rect: .full, fill: .aspectFill),
                         overlays: [.init(id: "a", kind: "rightColumn", rect: NormalizedRect(x: 0.8, y: 0.4, width: 0.2, height: 0.4))],
                         safeZone: .full, source: .init(urls: [], date: "", note: ""))
        p.safeZone = NormalizedRect(x: 0.05, y: 0.1, width: 0.9, height: 0.8)
        let card = cutaway("card", box: NormalizedRect(x: 0.6, y: 0.5, width: 0.3, height: 0.1), fit: .contain)
        let r = SafeZoneCheck.evaluate(captions: [], graphics: GraphicFrames.frames(timeline: timeline([card])), platforms: [p])
        #expect(!r.pass && r.graphics == 1 && r.platforms[0].actionColumn == 1 && r.platforms[0].worstText == "graphic card")
    }

    @Test func markdownMentionsGraphicsOnlyWhenChecked() {
        let p = Platform(id: .tiktok, name: "T", screen: .init(width: 9, height: 19.5), video: .init(rect: .full, fill: .aspectFill),
                         overlays: [], safeZone: .full, source: .init(urls: [], date: "", note: ""))
        var report = EvalReport(reference: "r", engines: [])
        report.safeZones = SafeZoneCheck.evaluate(captions: [], platforms: [p])
        #expect(EvalReportWriter.markdown(report).contains("(0 captions)"))
        report.safeZones = SafeZoneCheck.evaluate(captions: [], graphics: [CaptionFrame(text: "g", start: 0, rect: .full)], platforms: [p])
        #expect(EvalReportWriter.markdown(report).contains("(0 captions, 1 graphics)"))
    }
}
