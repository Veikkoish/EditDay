import EditDayCore
@testable import EditDayEval
import Testing

@Suite struct SafeZoneCheckTests {
    let platform = Platform(
        id: .tiktok, name: "T", screen: .init(width: 9, height: 19.5),
        video: .init(rect: .full, fill: .aspectFill), overlays: [],
        safeZone: NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.7),
        source: .init(urls: [], date: "", note: ""))

    func frame(_ text: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CaptionFrame {
        CaptionFrame(text: text, start: 1, rect: NormalizedRect(x: x, y: y, width: w, height: h))
    }

    @Test func insidePasses() {
        let r = SafeZoneCheck.evaluate(captions: [frame("ok", 0.2, 0.5, 0.5, 0.05), frame("edge", 0.1, 0.1, 0.8, 0.7)], platforms: [platform])
        #expect(r.pass)
        #expect(r.captions == 2)
    }

    @Test func countsEdgesAndWorst() {
        let r = SafeZoneCheck.evaluate(captions: [
            frame("wide", 0.05, 0.5, 0.9, 0.05),
            frame("low", 0.3, 0.78, 0.3, 0.12),
            frame("high", 0.3, 0.08, 0.3, 0.05),
        ], platforms: [platform])
        let p = r.platforms[0]
        #expect(!r.pass)
        #expect(p.violations == 3)
        #expect(p.left == 1 && p.right == 1 && p.bottom == 1 && p.top == 1)
        #expect(p.worstText == "low")
    }

    @Test func countsActionColumnInsideTheSafeZone() {
        var p = platform
        p.overlays = [.init(id: "actions", kind: "rightColumn", rect: NormalizedRect(x: 0.75, y: 0.4, width: 0.2, height: 0.4))]
        let under = frame("under", 0.6, 0.6, 0.25, 0.05)
        #expect(p.safeZone.contains(under.rect))
        let r = SafeZoneCheck.evaluate(captions: [under], platforms: [p])
        #expect(!r.pass && r.platforms[0].actionColumn == 1 && r.platforms[0].right == 0)
    }

    @Test func markdownBlockOnlyWhenPresent() {
        var report = EvalReport(reference: "r", engines: [])
        #expect(!EvalReportWriter.markdown(report).contains("Safe zones"))
        report.safeZones = SafeZoneCheck.evaluate(captions: [frame("wide", 0.05, 0.5, 0.9, 0.05)], platforms: [platform])
        let md = EvalReportWriter.markdown(report)
        #expect(md.contains("Safe zones: FAIL (1 captions)"))
        #expect(md.contains("- tiktok: 1 violation (left 1, right 1)"))
    }
}
