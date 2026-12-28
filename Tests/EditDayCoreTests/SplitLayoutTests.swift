import Foundation
import Testing
@testable import EditDayCore

/// Split screen: the two parts, how they are stored, and that a split goes wherever its overlay goes.
@Suite struct SplitLayoutTests {
    static let format = Format.vertical1080

    static func overlay(_ id: String = "o", _ range: ClosedRange<Double> = 1...3, _ side: SplitSide? = .top,
                        _ settings: SplitSettings = SplitSettings(), lane: Int = 0) -> Cutaway {
        var c = Cutaway(id: id, start: .t(range.lowerBound), end: .t(range.upperBound), kind: .photo, asset: "assets/a.png")
        (c.manualRange, c.lane) = (range, lane)
        c.setSplit(side, settings)
        return c
    }
    static func project(_ cutaways: [Cutaway]) -> Project {
        var p = Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "media/a.mp4", duration: 20, fps: 30)],
                        cuts: [Cut(id: "c1", source: "a", in: 0, out: 4), Cut(id: "c2", source: "a", in: 6, out: 10)])
        p.cutaways = cutaways
        return p
    }
    static func timeline(_ p: Project) -> RenderTimeline { TimelineBuilder.build(project: p, words: nil, captions: nil, style: .default) }

    @Test func partsMeetOnEvenPixels() {
        for (w, h) in [(1080, 1920), (1920, 1080), (1080, 1350), (2160, 3840), (720, 1280)] {
            let format = Format(width: w, height: h, fps: 30)
            // An edge moves by half a step at most: in 4:5 a step is 10 pixels, or the small preview would have a seam.
            let step = (w, h) == (1080, 1350) ? 10.0 : 4
            for side in SplitSide.allCases {
                for share in [0.2, 0.333, 0.5, 0.61, 0.8] {
                    for gap in [0, 0.004, 0.05] {
                        let split = SplitLayout(side: side, .init(share: share, gap: gap), format: format)
                        let length = Double(side.isStacked ? h : w)
                        let (a, b) = side.isFirst ? (split.overlay, split.speaker) : (split.speaker, split.overlay)
                        let (end, start) = side.isStacked ? (a.maxY, b.y) : (a.maxX, b.x)
                        #expect((a.x, a.y) == (0, 0) && abs(b.maxX - 1) < 1e-9 && abs(b.maxY - 1) < 1e-9)
                        for edge in [end * length, start * length] {
                            #expect(abs((edge / 2).rounded() * 2 - edge) < 1e-6, "whole pixels in a preview at half the size")
                        }
                        #expect(abs(start - end - gap) <= (step / 2 + 0.1) / length && (gap > 0 || abs(start - end) < 1e-12))
                        let part = side.isStacked ? split.overlay.height : split.overlay.width
                        #expect(abs(part - share * (1 - gap)) <= step / length)
                        let size = split.overlaySize(format)
                        #expect(size.0 % 2 == 0 && size.1 % 2 == 0 && size.0 <= w && size.1 <= h)
                    }
                }
            }
        }
        let half = SplitLayout(side: .top, format: Self.format)
        #expect(half.overlay == NormalizedRect(x: 0, y: 0, width: 1, height: 0.5) && half.speaker == NormalizedRect(x: 0, y: 0.5, width: 1, height: 0.5))
        #expect(half.seam == 0.5 && half.overlaySize(Self.format) == (1080, 960) && half.speakerAspect(width: 1080, height: 1920) == 1.125)
        #expect(SplitLayout(side: .left, format: Self.format).seam == nil)
        #expect(SplitLayout(side: .bottom, .init(share: 9), format: Self.format) == SplitLayout(side: .bottom, format: Self.format), "a newer version's range")
    }

    @Test func roundTrips() throws {
        func decoded(_ json: String) throws -> Cutaway { try JSONDecoder().decode(Cutaway.self, from: Data(json.utf8)) }
        func again(_ c: Cutaway) throws -> Cutaway { try JSONDecoder().decode(Cutaway.self, from: JSONEncoder().encode(c)) }
        let old = try decoded(#"{"id":"g","start":{"t":0},"end":{"t":2},"placement":"full","kind":"photo","asset":"a.png"}"#)
        #expect(old.split == nil && old.placement.side == nil)
        #expect(!String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("split"))
        let new = try decoded(#"{"id":"g","start":{"t":0},"end":{"t":2},"placement":"left","split":{"share":0.4,"gap":0.01,"curve":3},"kind":"photo","asset":"a.png"}"#)
        #expect(new.placement == .left && new.split?.share == 0.4 && new.split?.extras["curve"] == .number(3))
        #expect(try again(new) == new)
        // Known to a newer version: kept, and not drawn.
        let strange = try decoded(#"{"id":"g","start":{"t":0},"end":{"t":2},"placement":"corner","split":{},"kind":"photo","asset":"a.png"}"#)
        #expect(try again(strange) == strange && !strange.placement.isRendered)
        let shown = Self.timeline(Self.project([Self.overlay("o", 1...3, .bottom, .init(share: 0.3))]))
        #expect(try JSONDecoder().decode(RenderTimeline.self, from: JSONEncoder().encode(shown)) == shown)
    }

    @Test func settingIt() {
        var c = Self.overlay("o", 1...3, nil)
        c.transform = OverlayTransform(x: 0.2, y: 0.3, scale: 0.4, opacity: 0.7)
        c.setSplit(.top)
        #expect(c.placement == .top && c.split == nil && c.transform == OverlayTransform(opacity: 0.7), "it fills its part")
        c.transform = OverlayTransform(scale: 1.5)
        c.setSplit(.bottom, .init(share: 0.4))
        #expect(c.transform?.scale == 1.5 && c.split?.share == 0.4, "one that is in a part already keeps its size")
        c.setSplit(nil, .init(share: 0.4))
        #expect(c.placement == .full && c.split == nil)
    }

    @Test func builtForItsTime() throws {
        let timeline = Self.timeline(Self.project([Self.overlay()])), clip = try #require(timeline.cutaways.first)
        #expect(clip.placement.box == clip.split?.overlay && clip.placement.fit == .cover)
        #expect([0.99, 1, 2.99, 3].map { timeline.split(at: $0) != nil } == [false, true, true, false])
        #expect(timeline.splits(from: 0, to: 1).isEmpty && timeline.splits(from: 0, to: 1.1).count == 1 && timeline.compositionSections.isEmpty)
        #expect(clip.isBackground(transform: OverlayTransform()) && !clip.fillsCanvas(transform: OverlayTransform()))
        // The top overlay with a split decides; one on the whole picture does not.
        let two = Self.timeline(Self.project([Self.overlay("low", 1...3, .bottom, lane: -1), Self.overlay("high", 2...4, .top), Self.overlay("text", 0...4, nil, lane: 1)]))
        #expect([1.5, 2.5, 3.5].map { two.split(at: $0)?.side } == [.bottom, .top, .top])
        // Moved out of its part it is not seen, so it is not in the way either.
        var moved = Self.overlay()
        moved.transform = OverlayTransform(y: 0.3)
        let seen = try #require(Self.timeline(Self.project([moved])).cutaways[0].visibleFootprint(atOutput: 2))
        #expect(abs(seen.y - 0.3) < 1e-9 && abs(seen.maxY - 0.5) < 1e-9)
    }

    /// Nothing about a split is stored outside its overlay, so every edit takes it along.
    @Test func editsTakeItAlong() throws {
        func range(_ p: Project) -> [Range<Int>] {
            let t = Self.timeline(p)
            return t.cutaways.filter { $0.split != nil }.map { Int(($0.outputStart * 30).rounded())..<Int(($0.outputEnd * 30).rounded()) }
        }
        func edited(_ edits: [PrecisionEdit], _ start: Project) throws -> Project {
            try edits.reduce(start) { p, edit in
                var p = p
                let timeline = Self.timeline(p)
                if try !PrecisionPicture.apply(edit, project: &p, timeline: timeline) { try PrecisionOverlay.apply(edit, project: &p, timeline: timeline) }
                return p
            }
        }
        let start = Self.project([Self.overlay("o", 1...3, .bottom, .init(share: 0.4))])
        #expect(range(start) == [30..<90])
        #expect(range(try edited([.moveGraphic("o", startFrame: 60, lane: 0)], start)) == [60..<120])
        #expect(range(try edited([.trim(.graphic("o"), .start, 45)], start)) == [45..<90])
        let halves = try edited([.split(.graphic("o"), 50)], start)
        #expect(range(halves) == [30..<50, 50..<90] && halves.cutaways.allSatisfy { $0.placement == .bottom && $0.split?.share == 0.4 })
        #expect(range(try edited([.delete(.graphic("o"))], start)).isEmpty)
        // A clip in front of it is taken out, and the rest closes up.
        #expect(range(try edited([.moveGraphic("o", startFrame: 150, lane: 0), .delete(.picture("c1"))], start)) == [30..<90])
        var off = start
        off.cutaways[0].hidden = true
        #expect(TimelineBuilder.buildDetailed(project: Self.project([]), words: nil, captions: nil, style: .default, hidden: off.cutaways).timeline.split(at: 2) == nil)
    }

    @Test func notMovedToV1() {
        var p = Self.project([Self.overlay("o", 1...3)])
        p.cutaways[0].kind = .video
        #expect(throws: (any Error).self) {
            try PrecisionPicture.fromVideo("o", frame: 30, source: p.sources[0], project: &p, timeline: Self.timeline(p))
        }
    }

    // MARK: - Captions and graphics

    @Test func captionsGoToTheSeamOncePerCaption() {
        var timeline = Self.timeline(Self.project([Self.overlay("o", 1...3, .top, .init(share: 0.4)), Self.overlay("s", 5...6, .left)]))
        func seam(_ a: Double, _ b: Double) -> Double? { timeline.seam(of: .init(text: "x", start: a, end: b)) }
        #expect(seam(1.2, 1.8) == 0.4 && seam(0, 0.9) == nil)
        #expect(seam(0.5, 1.6) == 0.4 && seam(0.5, 1.4) == nil, "where most of it is")
        #expect(seam(5.1, 5.9) == nil, "side by side there is no seam to sit on")
        timeline.cutaways[0].split = nil
        #expect(seam(1.2, 1.8) == nil)
    }

    /// The seam is inside every platform's safe zone, and the room for a graphic keeps clear of it and of the platforms' buttons.
    @Test func graphicsKeepClearOfCaptionsAndButtons() throws {
        func on(_ box: NormalizedRect, _ split: SplitLayout) -> NormalizedRect {
            NormalizedRect(x: split.overlay.x + box.x * split.overlay.width, y: split.overlay.y + box.y * split.overlay.height,
                           width: box.width * split.overlay.width, height: box.height * split.overlay.height)
        }
        let platforms = try PlatformLoader.loadAll(), usual = SafeArea.captionPlacement(style: .default, platforms: platforms)
        for side in SplitSide.allCases {
            for share in [0.3, 0.5, 0.7] {
                let split = SplitLayout(side: side, .init(share: share), format: Self.format)
                let box = SafeArea.motionBox(in: split, captionPlacement: usual, style: .default, platforms: platforms)
                #expect(box.width > 0.25 && on(box, split).height >= 0.1 && NormalizedRect.full.contains(box), "\(side) \(share): \(box)")
                let on = on(box, split)
                for p in platforms {
                    // The lowest 30 % is under the platforms' titles whatever one does.
                    if side != .bottom || share > 0.3 { #expect(p.safeZone.contains(on)) }
                    for overlay in p.overlays where overlay.kind == "rightColumn" { #expect(!p.canvasRect(fromScreen: overlay.rect).intersects(on)) }
                }
                if let seam = split.seam { #expect(!on.intersects(NormalizedRect(x: 0, y: seam - CaptionStyle.default.size, width: 1, height: 2 * CaptionStyle.default.size))) }
            }
        }
    }

    @Test func slidesInFromTheEdgeOfItsPart() {
        let motion = OverlayMotion(in: OverlayAnimation(.slide), out: OverlayAnimation(.slide))
        let part = NormalizedRect(x: 0, y: 0, width: 1, height: 0.5)
        #expect(abs(motion.look(at: 0, duration: 3, resting: part, in: part).y - 0.5) < 1e-9, "up from the seam")
        #expect(abs(motion.look(at: 0, duration: 3, resting: part).y - 1) < 1e-9)
        #expect(motion.look(at: 1.5, duration: 3, resting: part, in: part) == .rest)
    }
}
