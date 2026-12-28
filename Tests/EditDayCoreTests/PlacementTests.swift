import CoreGraphics
import Foundation
import Testing
@testable import EditDayCore

@Suite struct SafeAreaTests {
    private func close(_ a: Double, _ b: Double, _ tol: Double = 1e-3) -> Bool { abs(a - b) <= tol }

    @Test func boxFromBundledPlatforms() throws {
        let box = SafeArea.captionPlacement(style: .default, platforms: try PlatformLoader.loadAll()).box
        #expect(close(box.x, 0.205) && close(box.maxX, 0.795), "x \(box.x)–\(box.maxX)")
        #expect(close(box.y, 0.135) && close(box.maxY, 0.740), "y \(box.y)–\(box.maxY)")
    }

    @Test func columnIgnoredOutsideItsBand() throws {
        var style = CaptionStyle.default
        style.centerY = 0.30
        let box = SafeArea.captionPlacement(style: style, platforms: try PlatformLoader.loadAll()).box
        #expect(box.maxX > 0.80)
    }

    @Test func noPlatformsIsInsetCanvas() {
        let box = SafeArea.captionPlacement(style: .default, platforms: []).box
        #expect(close(box.x, 0.01) && close(box.maxX, 0.99) && close(box.y, 0.01) && close(box.maxY, 0.99))
    }

    @Test(arguments: [CGSize(width: 1080, height: 1920), CGSize(width: 540, height: 960)])
    func framePassesEveryPlatform(canvas: CGSize) throws {
        let platforms = try PlatformLoader.loadAll()
        let p = SafeArea.captionPlacement(style: .default, platforms: platforms)
        let size = CGSize(width: (p.box.width * canvas.width).rounded(.down), height: 0.069 * canvas.height)
        for centerY in [0.05, 0.70, 0.95] {
            let f = SafeArea.captionFrame(imagePixels: size, centerY: centerY, placement: p, canvas: canvas)
            #expect(p.box.contains(f, tolerance: 1e-6))
            #expect(close(f.x * canvas.width, (f.x * canvas.width).rounded(), 1e-6))
        }
        let f = SafeArea.captionFrame(imagePixels: size, centerY: 0.70, placement: p, canvas: canvas)
        for platform in platforms { #expect(!platform.safeZoneFinding(for: f).isViolation) }
    }

    @Test func coverRect() {
        let wide = SafeArea.coverRect(imageAspect: 16.0 / 9.0, box: .full, canvasAspect: 9.0 / 16.0)
        #expect(close(wide.height, 1) && close(wide.width, 256.0 / 81.0) && close(wide.x + wide.width / 2, 0.5))
        let tall = SafeArea.coverRect(imageAspect: 0.25, box: .full, canvasAspect: 9.0 / 16.0)
        #expect(close(tall.width, 1) && close(tall.height, 2.25) && close(tall.y + tall.height / 2, 0.5))
    }
}

@Suite struct CutawayMappingTests {
    /// Ten one-second words; source second 4–6 is cut, so output = 0–4, 4–8 (source 6–10).
    private let words = WordTranscript(engine: "test", source: "a",
                                       words: (0..<10).map { Word(text: "w\($0)", start: Double($0), end: Double($0) + 1) })
    private let map = TimelineMap(cuts: [Cut(id: "c1", source: "a", in: 0, out: 4), Cut(id: "c2", source: "a", in: 6, out: 10)])

    private func cut(_ id: String, _ start: Anchor, _ end: Anchor, kind: CutawayKind = CutawayKind(rawValue: "photo"),
                     placement: CutawayPlacement = .full, asset: String? = "assets/x.png", motion: String? = nil,
                     params: JSONValue? = nil) -> Cutaway {
        Cutaway(id: id, start: start, end: end, placement: placement, kind: kind, asset: asset, motion: motion, params: params)
    }

    private func run(_ list: [Cutaway], words: WordTranscript?) -> (kept: [RenderTimeline.Cutaway], dropped: [DroppedCutaway]) {
        TimelineBuilder.mapCutaways(list, words: words, map: map, talentSourceId: "a", format: .vertical1080)
    }

    @Test func wordAndTimeAnchors() {
        let r = run([cut("w", .word(1), .word(2), motion: "slow-push"),
                     cut("t", .t(7), .t(8.5), kind: CutawayKind(rawValue: "video"), params: .object(["in": .number(2)]))],
                    words: words)
        #expect(r.dropped.isEmpty)
        #expect(r.kept.map(\.id) == ["w", "t"])
        #expect(r.kept[0].outputStart == 1 && r.kept[0].outputEnd == 3 && r.kept[0].motion == "slow-push")
        #expect(r.kept[1].outputStart == 5 && r.kept[1].outputEnd == 6.5 && r.kept[1].assetIn == 2)
    }

    @Test func clampsToKeptMaterial() {
        let r = run([cut("end", .word(3), .word(4)), cut("start", .word(5), .word(7))], words: words)
        #expect(r.kept.map(\.id) == ["end", "start"])
        #expect(r.kept[0].outputStart == 3 && r.kept[0].outputEnd == 4)
        #expect(r.kept[1].outputStart == 4 && r.kept[1].outputEnd == 6)
    }

    @Test func dropsWithReasons() {
        let r = run([cut("cut", .word(4), .word(5)), cut("short", .t(1), .t(1.3)),
                     cut("motion", .t(1), .t(3), kind: CutawayKind(rawValue: "text")),
                     cut("pip", .t(1), .t(3), placement: CutawayPlacement(rawValue: "pip")),
                     cut("none", .t(1), .t(3), asset: nil), cut("range", .word(1), .word(99))], words: words)
        #expect(r.kept.map(\.id) == ["short"])
        let reasons = Dictionary(uniqueKeysWithValues: r.dropped.map { ($0.id, $0.reason) })
        #expect(reasons == ["cut": .fullyCut, "motion": .unsupportedKind,
                            "pip": .unsupportedPlacement, "none": .missingAsset, "range": .invalidAnchor])
        #expect(run([cut("x", .word(1), .word(2))], words: nil).dropped.first?.reason == .invalidAnchor)
    }

    @Test func laterStartTruncatesEarlier() {
        let r = run([cut("b", .t(2), .t(4)), cut("a", .t(0), .t(3)), cut("sliver", .t(7), .t(9)),
                     cut("last", .t(7.2), .t(10))], words: words)
        #expect(r.kept.map(\.id) == ["a", "b", "sliver", "last"])
        #expect(r.kept[0].outputEnd == 2)
        #expect(r.dropped.isEmpty)
    }

    @Test func timelineDecodesWithoutCutaways() throws {
        let json = #"{"width":1080,"height":1920,"fps":30,"segments":[],"captions":[]}"#
        #expect(try JSONDecoder().decode(RenderTimeline.self, from: Data(json.utf8)).cutaways.isEmpty)
    }
}
