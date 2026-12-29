import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Split screens through the real compositor: `bright` is one gray, the recordings have a color in every corner.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct SplitRenderTests {
    typealias Look = ClipLookRenderTests
    typealias Rig = TransitionRenderTests

    static func overlay(_ side: SplitSide?, _ settings: SplitSettings = SplitSettings(), _ range: ClosedRange<Double> = 1...2,
                        width: Int = 192, height: Int = 320) -> RenderTimeline.Cutaway {
        var c = RenderTimeline.Cutaway(id: "o", kind: "video", asset: "bright.mp4", outputStart: range.lowerBound, outputEnd: range.upperBound)
        c.split = side.map { SplitLayout(side: $0, settings, format: Format(width: width, height: height, fps: 30)) }
        if let split = c.split { c.placement = LayerPlacement(box: split.overlay, fit: .cover) }
        return c
    }
    static func timeline(_ c: RenderTimeline.Cutaway, _ source: String = "tall", _ change: (inout RenderTimeline.Segment) -> Void = { _ in }) -> RenderTimeline {
        var timeline = Look.timeline(source, change)
        timeline.cutaways = [c]
        return timeline
    }
    static func generator(_ timeline: RenderTimeline, faces: [String: FacePath] = [:], assets: Bool = true) async throws -> AVAssetImageGenerator {
        let f = try Look.shared.get()
        let sources = ["tall": f.tall, "wide": f.wide, "sea": f.sea]
        return Rig.generator(try await CompositionBuilder.build(timeline: timeline, sources: sources, cutawayAssets: assets ? ["o": f.bright] : [:],
                                                                renderID: UUID(), faces: faces))
    }
    static func frame(_ timeline: RenderTimeline, _ n: Int = 45, faces: [String: FacePath] = [:]) async throws -> CGImage {
        try await Rig.frame(try await generator(timeline, faces: faces), n)
    }
    static func isGray(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 170 && c.g > 170 && c.b > 170 }
    static func isBlack(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r + c.g + c.b < 12 }
    /// Rows (or columns) in the middle of the other axis that are the overlay's gray, and that are black.
    static func lines(_ image: CGImage, columns: Bool = false) -> (gray: [Int], black: [Int]) {
        let (px, w, h) = RenderTestSupport.rgba(image)
        var out: (gray: [Int], black: [Int]) = ([], [])
        for n in 0..<(columns ? w : h) {
            let i = columns ? (h / 4 * w + n) * 4 : (n * w + w / 4) * 4, c = (r: Int(px[i]), g: Int(px[i + 1]), b: Int(px[i + 2]))
            if isGray(c) { out.gray.append(n) } else if isBlack(c) { out.black.append(n) }
        }
        return out
    }

    @Test func everySideShareAndGap() async throws {
        for side in SplitSide.allCases {
            for settings in [SplitSettings(), .init(share: 0.4, gap: 0.05)] {
                let c = Self.overlay(side, settings), split = try #require(c.split), length = side.isStacked ? 320.0 : 192.0
                let image = try await Self.frame(Self.timeline(c)), seen = Self.lines(image, columns: !side.isStacked)
                let (from, to) = side.isStacked ? (split.overlay.y, split.overlay.maxY) : (split.overlay.x, split.overlay.maxX)
                #expect(seen.gray == Array(Int((from * length).rounded())..<Int((to * length).rounded())), "\(side) \(settings.share)")
                #expect(seen.black.count == (settings.gap == 0 ? 0 : side.isStacked ? 16 : 8), "\(side): the gap is the layout's black, and there is no seam without one")
                // The speaker's part shows all of the recording's width or height, not what was behind the overlay.
                let corners = side.isStacked ? [(0.1, split.speaker.midY - 0.08, "R"), (0.9, split.speaker.midY + 0.08, "Y")]
                    : [(split.speaker.midX - 0.1, 0.1, "R"), (split.speaker.midX + 0.1, 0.9, "Y")]
                for (x, y, name) in corners {
                    let color = Rig.color(image, x, y)
                    #expect(name == "R" ? color.r > 180 && color.g < 80 : color.r > 160 && color.g > 160 && color.b < 80, "\(side) \(name): \(color)")
                }
            }
        }
    }

    /// Exactly the frames of the overlay, also at 29.97 and when it starts between two frames.
    @Test func noFrameWithAnEmptyPart() async throws {
        for (fps, range) in [(30.0, 1.0...2.0), (30.0, 1.0104...1.9871), (30000.0 / 1001, 1.0337...1.9999), (25.0, 0.9996...2.0004)] {
            var timeline = Self.timeline(Self.overlay(.top, .init(), range))
            timeline.fps = fps
            let whole = Look.timeline(), generator = try await Self.generator(timeline), plain = try await Self.generator({ var t = whole; t.fps = fps; return t }())
            for edge in [range.lowerBound, range.upperBound] {
                for n in Int(edge * fps) - 2...Int(edge * fps) + 2 {
                    let time = CMTime(seconds: Double(n) / fps, preferredTimescale: 90000)
                    let image = try await generator.image(at: time).image, gray = Self.isGray(Rig.color(image, 0.25, 0.2))
                    if !gray {
                        let other = try await plain.image(at: time).image
                        #expect(RenderTestSupport.rgba(image).pixels == RenderTestSupport.rgba(other).pixels, "\(fps) frame \(n): the whole picture, or a whole split")
                    } else { #expect(Rig.color(image, 0.1, 0.65).r > 180 && Rig.color(image, 0.9, 0.85).r > 160, "\(fps) frame \(n)") }
                }
            }
        }
        // A file that is gone splits nothing.
        let without = try await Rig.frame(try await Self.generator(Self.timeline(Self.overlay(.top)), assets: false), 45)
        #expect(Look.corners(without) == "RGBY")
    }

    /// Larger, moved or sliding in, the overlay stays inside its part, and the speaker's part is the same to the pixel.
    @Test func theOverlayStaysInItsPart() async throws {
        let still = try await Self.frame(Self.timeline(Self.overlay(.top)))
        func lower(_ image: CGImage) -> ArraySlice<UInt8> {
            let (px, w, h) = RenderTestSupport.rgba(image)
            return px[(h / 2 * w * 4)...]
        }
        for change in [{ $0.transform = OverlayTransform(y: 0.2, scale: 2) }, { $0.animateIn = OverlayAnimation(.slide, seconds: 1) },
                       { $0.animateIn = OverlayAnimation(.pop, seconds: 1) }, { $0.fades = ClipFades(fadeIn: 1, fadeOut: 0) },
                       { $0.hasBackdrop = true; $0.animateIn = OverlayAnimation(.slide, seconds: 1, direction: .down) }]
            as [(inout RenderTimeline.Cutaway) -> Void] {
            var c = Self.overlay(.top)
            change(&c)
            let generator = try await Self.generator(Self.timeline(c))
            for n in [33, 45] { #expect(lower(try await Rig.frame(generator, n)) == lower(still)) }
        }
        var c = Self.overlay(.bottom)
        c.animateIn = OverlayAnimation(.slide, seconds: 1)
        let early = Self.lines(try await Self.frame(Self.timeline(c), 33)).gray
        #expect(early.first ?? 0 > 200 && early.last == 319, "it comes up from below, in its part")
    }

    /// Two clips joined inside the split, and at its start: the overlay is a cut, and the transition runs in the speaker's part.
    @Test func transitionsRunInTheSpeakersPart() async throws {
        for kind in [TransitionKind.dissolve, .slide, .dip] {
            for range in [0.5...2.5, 1.5...2.5] {
                var timeline = Self.timeline(Self.overlay(.top, .init(), range))
                timeline.segments[0].sourceOut = 1.5
                var next = RenderTimeline.Segment(sourceId: "sea", sourceIn: 0.5, sourceOut: 2, outputStart: 1.5)
                (next.cutID, next.transition) = ("c2", ClipTransition(kind, seconds: 0.6))
                timeline.segments.append(next)
                let generator = try await Self.generator(timeline)
                for n in [37, 42, 44, 45, 48, 52, 60] {
                    let image = try await Rig.frame(generator, n), split = Double(n) / 30 >= range.lowerBound - 1e-6
                    #expect(Self.isGray(Rig.color(image, 0.5, 0.25)) == split, "\(kind) frame \(n)")
                    if kind != .dip { #expect(!Self.isBlack(Rig.color(image, 0.5, 0.8)), "\(kind) frame \(n): no empty part") }
                }
                let after = Rig.color(try await Rig.frame(generator, 60), 0.5, 0.75)
                #expect(after.g > 150 && after.b > 150 && after.r < 80)
            }
        }
    }

    @Test func theFaceIsKeptInThePart() async throws {
        let c = Self.overlay(.top), split = try #require(c.split)
        // The white dot of the recording is where the face is: a third from the top.
        let track = FaceTrack(width: 192, height: 320, samples: (0..<20).map { .init(time: 0.1 + Double($0) * 0.2, faces: [.init(x: 0.25, y: 0.3, width: 0.12, height: 0.1)]) })
        let path = try #require(FacePath(track, frameAspect: split.speakerAspect(width: 192, height: 320)))
        func dot(_ faces: [String: FacePath]) async throws -> (x: Double, y: Double, count: Int) {
            Look.middle(try await Self.frame(Self.timeline(c), faces: faces)) { r, g, b in r > 225 && g > 225 && b > 225 }
        }
        let middle = try await dot([:]), kept = try await dot([FacePath.key(cut: "c1", in: split): path])
        #expect(kept.count > 100 && kept.y > middle.y + 25, "\(middle) \(kept)")
        #expect(try await dot(["c1": path]).y == middle.y, "a path for the whole picture is not one for a part")
    }

    /// The layout, a fitted clip's blurred copy and a clip's own place all work inside the part.
    @Test func layoutsInsideThePart() async throws {
        var timeline = Self.timeline(Self.overlay(.top, .init(gap: 0.05)))
        timeline.compositionSections = [.init(startMs: 0, endMs: 3000, mode: .video, scale: 0.5, colorHex: "#20C0C0")]
        let small = try await Self.frame(timeline)
        for (x, y) in [(0.1, 0.55), (0.9, 0.95), (0.5, 0.49)] { let c = Rig.color(small, x, y); #expect(c.g > 170 && c.r < 60, "the layout's color: \(c)") }
        #expect(Rig.color(small, 0.4, 0.7).r > 180 && Self.isGray(Rig.color(small, 0.1, 0.1)))
        timeline.compositionSections = [.init(startMs: 0, endMs: 3000, mode: .hidden)]
        #expect(Self.isBlack(Rig.color(try await Self.frame(timeline), 0.5, 0.8)))
        let fitted = try await Self.frame(Self.timeline(Self.overlay(.left), "wide") { $0.cropMode = Crop.fit; $0.backdrop = ClipBackdrop() })
        #expect(Rig.color(fitted, 0.55, 0.45).r > 180 && Rig.color(fitted, 0.95, 0.55).r > 160 && Rig.color(fitted, 0.6, 0.45).g < 80, "all of it in the right half")
        #expect((40...500).contains(Rig.color(fitted, 0.75, 0.1).r + Rig.color(fitted, 0.75, 0.1).g), "blurred copy above it")
    }

    /// A preview at half the size and a larger export show the same parts.
    @Test func theSameAtEverySize() async throws {
        let f = try Look.shared.get(), timeline = Self.timeline(Self.overlay(.bottom, .init(share: 0.35), width: 192, height: 320))
        var seen: [[Double]] = []
        for scale in [0.5, 1, 3] {
            let built = try await CompositionBuilder.build(timeline: timeline, sources: ["tall": f.tall], cutawayAssets: ["o": f.bright],
                                                           renderSize: CGSize(width: 192 * scale, height: 320 * scale), renderID: UUID())
            let lines = Self.lines(try await Rig.frame(Rig.generator(built), 45))
            #expect(lines.black.isEmpty)
            seen.append([Double(lines.gray.first ?? 0) / scale, Double(lines.gray.count) / scale])
        }
        #expect(seen[0] == seen[1] && seen[1] == seen[2], "\(seen)")
    }
}
