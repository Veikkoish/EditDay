import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// A horizontal recording shown whole and the blurred copy of it around, through the real compositor.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct BackdropRenderTests {
    typealias Look = ClipLookRenderTests
    typealias Rig = TransitionRenderTests

    static func fitted(_ source: String = "wide", blur: Double? = 0.5, _ change: (inout RenderTimeline.Segment) -> Void = { _ in }) -> RenderTimeline {
        Look.timeline(source) {
            $0.cropMode = Crop.fit
            $0.backdrop = blur.map { ClipBackdrop(strength: $0) }
            change(&$0)
        }
    }
    static func levels(_ image: CGImage) -> (pixels: [UInt8], width: Int, height: Int) { RenderTestSupport.rgba(image) }
    static func sum(_ c: (r: Int, g: Int, b: Int)) -> Int { c.r + c.g + c.b }

    /// `wide` is 320×192 in 192×320: it lies between 102 and 218 of 320.
    @Test func theWholePictureShows() async throws {
        for blur in [nil, 0.5] {
            let image = try await Look.frame(Self.fitted(blur: blur))
            #expect(Rig.color(image, 0.02, 0.35).r > 180 && Rig.color(image, 0.98, 0.35).g > 160)
            #expect(Rig.color(image, 0.02, 0.65).b > 180 && Rig.color(image, 0.98, 0.65).r > 160)
            for (x, y) in [(0.1, 0.1), (0.9, 0.1), (0.1, 0.9), (0.9, 0.9)] {
                let around = Self.sum(Rig.color(image, x, y))
                #expect(blur == nil ? around == 0 : (80...330).contains(around), "\(x), \(y): \(around)")
            }
            // The blurred copy fills the canvas the same way round.
            if blur != nil { #expect(Rig.color(image, 0.05, 0.05).r > 100 && Rig.color(image, 0.95, 0.95).g > 80) }
        }
    }

    /// One plain color comes out as one plain color: no dark rim, no line along the canvas or the picture.
    @Test func noEdges() async throws {
        for (change, name) in [({ _ in }, "fitted"), ({ $0.orientation = .init(rotation: 90) }, "turned"),
                               ({ $0.cropMode = "center"; $0.transform = OverlayTransform(x: 0.123, y: -0.1, scale: 0.517) }, "smaller")]
            as [((inout RenderTimeline.Segment) -> Void, String)] {
            for strength in [0.1, 1] {
                let (px, w, h) = Self.levels(try await Look.frame(Self.fitted("bright", blur: strength, change)))
                let picture = Int(px[(h / 2 * w + w / 2) * 4]), dark = Int(px[(3 * w + 2) * 4])
                // Reading a frame as RGB lifts the dark tones a little.
                #expect(abs(Double(dark) / Double(picture) - ClipBackdrop.brightness) < 0.05)
                var odd = 0
                // A smaller picture lies between pixels: its rim may be anything between the two.
                for i in stride(from: 0, to: w * h * 4, by: 4) where Int(px[i]) < dark - 2 || Int(px[i]) > picture + 2 { odd += 1 }
                #expect(odd == 0, "\(name) \(strength): \(odd) of \(w * h)")
                for i in [0, w - 1, (h - 1) * w, h * w - 1] { #expect(abs(Int(px[i * 4]) - dark) < 3, "\(name): the corners are filled") }
            }
        }
    }

    /// A preview, the export and a larger export blur the same picture.
    @Test func theSameLookAtEverySize() async throws {
        var small = Self.fitted(), large = small
        (small.width, small.height, large.width, large.height) = (108, 180, 648, 1080)
        let (a, b) = (try await Look.frame(small), try await Look.frame(large))
        for (x, y) in [(0.02, 0.02), (0.5, 0.1), (0.8, 0.2), (0.3, 0.8), (0.98, 0.98)] {
            let (one, other) = (Rig.color(a, x, y), Rig.color(b, x, y))
            #expect(abs(one.r - other.r) < 6 && abs(one.g - other.g) < 6 && abs(one.b - other.b) < 6, "\(x), \(y): \(one) \(other)")
        }
    }

    @Test func aClipThatFillsTheCanvasIsDrawnAsBefore() async throws {
        let plain = try await Look.frame(Look.timeline())
        let blurred = try await Look.frame(Look.timeline { $0.backdrop = ClipBackdrop() })
        #expect(Rig.same(plain, blurred))
        // Its shape is the canvas's: fitting changes nothing either.
        let fitted = try await Look.frame(Self.fitted("tall", blur: nil))
        #expect(Rig.same(plain, fitted))
    }

    @Test func aFadeTakesBothAndOpacityOnlyThePicture() async throws {
        let faded = Rig.generator(try await Look.built(Self.fitted("bright") { $0.fades = ClipFades(fadeIn: 1) }))
        let first = try await Rig.frame(faded, 0)
        #expect(Self.sum(Rig.color(first, 0.5, 0.1)) == 0 && Self.sum(Rig.color(first)) == 0)
        let (half, full) = (try await Rig.frame(faded, 15), try await Rig.frame(faded, 45))
        for y in [0.1, 0.5] {
            let part = Double(Rig.color(half, 0.5, y).r) / Double(Rig.color(full, 0.5, y).r)
            #expect(abs(part - 0.5) < 0.05, "\(y): \(part)")
        }
        let clear = try await Look.frame(Self.fitted("bright") { $0.transform = OverlayTransform(opacity: 0) })
        #expect(abs(Rig.color(clear).r - Rig.color(full, 0.5, 0.1).r) < 3, "the copy is behind it too")
        // To the color of the layout.
        var layout = Self.fitted("bright") { $0.fades = ClipFades(fadeIn: 1) }
        layout.compositionSections = [CompositionSection(startMs: 0, endMs: 3000, mode: .video, colorHex: "#00A000")]
        let start = Rig.color(try await Look.frame(layout, 0))
        #expect(start.g > 140 && start.r < 20)
    }

    @Test func eachSideOfATransitionHasItsOwn() async throws {
        func two(_ kind: TransitionKind) -> RenderTimeline {
            var timeline = Self.fitted("wide") { $0.sourceOut = 1.5 }
            var next = RenderTimeline.Segment(sourceId: "bright", sourceIn: 0, sourceOut: 1.5, outputStart: 1.5, cropMode: Crop.fit)
            (next.cutID, next.transition, next.backdrop) = ("c2", ClipTransition(kind, seconds: 0.6), ClipBackdrop())
            timeline.segments.append(next)
            return timeline
        }
        let slide = Rig.generator(try await Look.built(two(.slide)))
        let (before, middle, after) = (try await Rig.frame(slide, 30), try await Rig.frame(slide, 45), try await Rig.frame(slide, 70))
        // Half way the second one is half in, with the grey around it.
        let grey = Rig.color(after, 0.4, 0.1), seen = Rig.color(middle, 0.9, 0.1)
        #expect(abs(grey.r - seen.r) < 6 && abs(grey.b - seen.b) < 6, "\(grey) \(seen)")
        #expect(Self.sum(Rig.color(middle, 0.05, 0.1)) != Self.sum(grey))
        let dissolve = try await Look.frame(two(.dissolve), 45)
        for (x, y) in [(0.1, 0.1), (0.9, 0.9), (0.1, 0.4)] {
            let (a, b, mixed) = (Rig.color(before, x, y), Rig.color(after, x, y), Rig.color(dissolve, x, y))
            #expect(abs(mixed.r - (a.r + b.r) / 2) < 14 && abs(mixed.g - (a.g + b.g) / 2) < 14, "\(x), \(y): \(a) \(b) \(mixed)")
        }
    }

    /// The copy is behind a layout's smaller picture, never in a cutout, which has a background of its own.
    @Test func inLayouts() async throws {
        let f = try Look.shared.get()
        var small = Self.fitted("bright")
        small.compositionSections = [CompositionSection(startMs: 0, endMs: 3000, mode: .video, scale: 0.5, colorHex: "#00A000")]
        let image = try await Look.frame(small), corner = Rig.color(image, 0.05, 0.05)
        #expect(abs(corner.r - corner.g) < 6 && corner.r > 100, "\(corner)")
        var cut = Look.timeline { $0.transform = OverlayTransform(scale: 0.5); $0.backdrop = ClipBackdrop() }
        cut.compositionSections = [CompositionSection(startMs: 0, endMs: 3000, mode: .cutout, colorHex: "#00A000")]
        let person = Rig.color(try await Look.frame(cut, cutout: CutoutInput(mattes: ["tall": f.matte], background: nil)), 0.05, 0.05)
        #expect(person.g > 140 && person.r < 20)
        cut.compositionSections = []
        let sea = Rig.color(try await Look.frame(cut, cutout: CutoutInput(mattes: ["tall": f.matte], background: .video(url: f.sea, loops: true, crop: nil))), 0.05, 0.05)
        #expect(sea.g > 170 && sea.r < 60, "\(sea)")
    }

    @Test func marksAndMattesGoAlong() async throws {
        let dot = Look.Footage.dot, mark = PictureHighlight(id: "h", shape: .box, rect: .init(x: dot.x - 0.08, y: dot.y - 0.045, width: 0.16, height: 0.09),
                                                            start: 0, draw: 0, color: "#FF00FF", width: 0.01)
        for o in [ClipOrientation(rotation: 90), .init(rotation: 12, flipX: true)] {
            let timeline = Self.fitted("tall") { $0.orientation = o; $0.highlights = [mark]; $0.punchIn = PunchIn(scale: 1.1) }
            let image = try await Look.frame(timeline), white = Look.middle(image, Look.isWhite), pink = Look.middle(image) { r, g, b in r > 170 && b > 170 && g < 100 }
            #expect(white.count > 40 && pink.count > 40 && hypot(white.x - pink.x, white.y - pink.y) < 2, "\(o): \(white) \(pink)")
            var person = timeline
            person.segments[0].highlights = nil
            person.compositionSections = [CompositionSection(startMs: 0, endMs: 3000, mode: .cutout, colorHex: "#00A000")]
            let cut = Look.middle(try await Look.frame(person, cutout: CutoutInput(mattes: ["tall": try Look.shared.get().matte], background: nil)), Look.isWhite)
            #expect(cut.count > 40 && hypot(cut.x - white.x, cut.y - white.y) < 1.5, "\(o): \(white) \(cut)")
        }
    }

    /// Steadied, frozen, speeding up and HDR footage has a copy of what is shown at that moment.
    @Test func itShowsTheSameMoment() async throws {
        let ramp = Self.fitted("hdr") { $0.ramp = SpeedRamp([.init(time: 0, speed: 0.5), .init(time: 3, speed: 2)]) }
        let hdr = try await Look.frame(ramp), inside = Rig.color(hdr), around = Rig.color(hdr, 0.5, 0.02)
        #expect(Self.sum(inside) > 200)
        // `hdr` has the canvas's shape: make it smaller to see around it.
        var small = ramp
        small.segments[0].transform = OverlayTransform(scale: 0.5)
        let shown = try await Look.frame(small), (a, b) = (Rig.color(shown), Rig.color(shown, 0.1, 0.1))
        #expect(abs(Double(b.r) / Double(max(1, a.r)) - ClipBackdrop.brightness) < 0.06, "\(a) \(b) \(around)")
        let still = Rig.generator(try await Look.built(Self.fitted { $0.freeze = 1 }))
        let (one, other) = (try await Rig.frame(still, 3), try await Rig.frame(still, 60))
        #expect(Rig.same(one, other))
    }
}
