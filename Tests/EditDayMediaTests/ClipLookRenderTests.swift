import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Place, fades, turn and mirror of V1 clips through the real compositor. Every corner of the recordings has its own colour, so
/// a turn or a mirror the wrong way shows.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct ClipLookRenderTests {
    typealias Rig = TransitionRenderTests

    final class Footage: Sendable {
        let dir: URL, tall: URL, wide: URL, bright: URL, matte: URL, sea: URL, phone: URL, hdr: URL
        /// The white dot of `tall`, in picture fractions.
        static let dot = PicturePoint(x: 0.3125, y: 0.375)

        init() throws {
            let folder = try RenderTestSupport.tempDir()
            func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
            dir = folder
            (tall, wide, bright, matte, sea) = (file("tall.mp4"), file("wide.mp4"), file("bright.mp4"), file("matte.mp4"), file("sea.mp4"))
            (phone, hdr) = (file("phone.mp4"), file("hdr.mov"))
            func corners(_ w: Int, _ h: Int, _ more: String = "") -> String {
                "color=c=black:s=\(w)x\(h):r=30:d=4,drawbox=0:0:\(w / 2):\(h / 2):0xD02020:fill,drawbox=\(w / 2):0:\(w / 2):\(h / 2):0x20C020:fill,"
                    + "drawbox=0:\(h / 2):\(w / 2):\(h / 2):0x2020D0:fill,drawbox=\(w / 2):\(h / 2):\(w / 2):\(h / 2):0xC0C020:fill\(more)"
            }
            for (url, picture) in [(tall, corners(192, 320, ",drawbox=52:112:16:16:white:fill")), (wide, corners(320, 192)),
                                   (bright, "color=c=0xC0C0C0:s=320x180:r=30:d=4"), (matte, "color=c=black:s=192x320:r=30:d=4,drawbox=52:112:16:16:white:fill"),
                                   (sea, "color=c=0x20C0C0:s=192x320:r=30:d=4")] {
                try RenderTestSupport.run(["-f", "lavfi", "-i", picture, "-c:v", "libx264", "-crf", "4", "-pix_fmt", "yuv420p", url.path])
            }
            // `tall` as a phone writes it: lying on its side, with a note to turn it.
            let lying = file("lying.mp4")
            try RenderTestSupport.run(["-i", tall.path, "-vf", "transpose=2", "-c:v", "libx264", "-crf", "4", "-pix_fmt", "yuv420p", lying.path])
            try RenderTestSupport.run(["-display_rotation", "-90", "-i", lying.path, "-c", "copy", phone.path])
            try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=0xC07040:s=192x320:r=30:d=4", "-f", "lavfi", "-i", "sine=d=4",
                                       "-pix_fmt", "yuv420p10le", "-c:v", "libx265", "-tag:v", "hvc1", "-crf", "8", "-c:a", "aac",
                                       "-x265-params", "log-level=0:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc",
                                       "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc", hdr.path])
        }
        deinit { try? FileManager.default.removeItem(at: dir) }
    }
    static let shared = Result { try Footage() }

    static func timeline(_ source: String = "tall", _ change: (inout RenderTimeline.Segment) -> Void = { _ in }) -> RenderTimeline {
        var segment = RenderTimeline.Segment(sourceId: source, sourceIn: 0, sourceOut: 3, outputStart: 0)
        segment.cutID = "c1"
        change(&segment)
        return RenderTimeline(width: 192, height: 320, fps: 30, segments: [segment], captions: [])
    }

    static func built(_ timeline: RenderTimeline, cutout: CutoutInput? = nil, steady: SteadySet = SteadySet()) async throws -> BuiltComposition {
        let f = try shared.get()
        return try await CompositionBuilder.build(timeline: timeline, sources: ["tall": f.tall, "wide": f.wide, "bright": f.bright, "phone": f.phone, "hdr": f.hdr],
                                                  renderID: UUID(), cutout: cutout, steady: steady)
    }
    static func frame(_ timeline: RenderTimeline, _ n: Int = 45, cutout: CutoutInput? = nil, steady: SteadySet = SteadySet()) async throws -> CGImage {
        try await Rig.frame(Rig.generator(try await built(timeline, cutout: cutout, steady: steady)), n)
    }

    /// The colours seen in the corners: top left, top right, bottom left, bottom right.
    static func corners(_ image: CGImage) -> String {
        [(0.1, 0.1), (0.9, 0.1), (0.1, 0.9), (0.9, 0.9)].map { x, y in
            let c = Rig.color(image, x, y)
            return (c.r > 120, c.g > 120, c.b > 120) == (true, false, false) ? "R" : c.r > 120 && c.g > 120 && c.b < 120 ? "Y"
                : c.g > 120 && c.b < 120 ? "G" : c.b > 120 && c.g < 120 ? "B" : "?"
        }.joined()
    }
    /// The middle of the box around the pixels that `match`, in canvas pixels, and how many there are.
    static func middle(_ image: CGImage, _ match: (Int, Int, Int) -> Bool) -> (x: Double, y: Double, count: Int) {
        let (px, w, h) = RenderTestSupport.rgba(image)
        var x = (low: w, high: 0), y = (low: h, high: 0), n = 0
        for row in 0..<h { for column in 0..<w {
            let i = (row * w + column) * 4
            if match(Int(px[i]), Int(px[i + 1]), Int(px[i + 2])) { x = (min(x.low, column), max(x.high, column)); y = (min(y.low, row), max(y.high, row)); n += 1 }
        } }
        return (Double(x.low + x.high) / 2, Double(y.low + y.high) / 2, n)
    }
    static func isWhite(_ r: Int, _ g: Int, _ b: Int) -> Bool { min(r, g, b) > 215 }

    // MARK: Turn and mirror

    @Test func quarterTurnsAndMirrors() async throws {
        for (o, tall) in [(ClipOrientation(), "RGBY"), (.init(rotation: 180), "YBGR"), (.init(flipX: true), "GRYB"), (.init(flipY: true), "BYRG"),
                          (.init(rotation: 90), "BRYG"), (.init(rotation: -90), "GYRB"), (.init(rotation: 90, flipX: true), "YGBR")] {
            for source in ["tall", "wide", "phone"] {
                #expect(Self.corners(try await Self.frame(Self.timeline(source) { $0.orientation = o })) == tall, "\(source) \(o)")
            }
        }
        // A horizontal recording turned to a vertical video shows all of itself: the borders of its quarters are in the middle.
        let turned = try await Self.frame(Self.timeline("wide") { $0.orientation = .init(rotation: 90) })
        #expect(Rig.color(turned, 0.48, 0.1).b > 150 && Rig.color(turned, 0.52, 0.1).r > 150)
        #expect(Rig.color(turned, 0.1, 0.485).b > 150 && Rig.color(turned, 0.1, 0.515).r > 150)
    }

    @Test func noAngleShowsWhatIsBehind() async throws {
        for angle in [1.0, 5, 30, 45, 60, 89, 90, 135, -10, -45, 180] {
            let image = try await Self.frame(Self.timeline("bright") { $0.orientation = .init(rotation: angle, flipX: angle < 0) })
            let (px, w, h) = RenderTestSupport.rgba(image)
            #expect(stride(from: 0, to: w * h * 4, by: 4).allSatisfy { px[$0] > 180 }, "\(angle)°")
        }
    }

    // MARK: Place, opacity, fades

    @Test func placeAndOpacity() async throws {
        let small = try await Self.frame(Self.timeline { $0.transform = OverlayTransform(x: 0.25, y: -0.25, scale: 0.5) })
        #expect(Rig.color(small, 0.6, 0.05).r > 180 && Rig.color(small, 0.95, 0.45).g > 160, "in the upper right quarter")
        for (x, y) in [(0.45, 0.1), (0.1, 0.1), (0.9, 0.55), (0.1, 0.9)] { #expect(Rig.color(small, x, y) == (0, 0, 0)) }
        let half = Rig.color(try await Self.frame(Self.timeline("bright") { $0.transform = OverlayTransform(opacity: 0.5) }))
        #expect((96...110).contains(half.r) && half.r == half.b, "\(half)")
        // Around a smaller picture a layout shows its own color.
        var layout = Self.timeline { $0.transform = OverlayTransform(scale: 0.5) }
        layout.compositionSections = [CompositionSection(startMs: 0, endMs: 3000, mode: .video, colorHex: "#FFFFFF")]
        let shown = try await Self.frame(layout)
        #expect(Self.isWhite(Rig.color(shown, 0.1, 0.1).r, Rig.color(shown, 0.1, 0.1).g, Rig.color(shown, 0.1, 0.1).b) && Rig.color(shown, 0.4, 0.4).r > 180)
    }

    @Test(arguments: [1.0, 2]) func fades(_ speed: Double) async throws {
        var timeline = Self.timeline("bright") { $0.fades = ClipFades(fadeIn: 0.5, fadeOut: 1); $0.speed = speed }
        let end = Int((timeline.duration * 30).rounded()), generator = Rig.generator(try await Self.built(timeline))
        let full = Double(Rig.color(try await Rig.frame(generator, 15)).r)
        #expect(full > 190)
        // Reading a frame as RGB lifts the dark tones a little.
        func level(_ n: Int) async throws -> Double { Double(Rig.color(try await Rig.frame(generator, n)).r) / full }
        #expect(try await level(0) == 0)
        for (n, wanted) in [(3, 0.2), (9, 0.6), (15, 1), (end - 30, 1), (end - 15, 0.5), (end - 3, 0.1)] {
            let seen = try await level(n)
            #expect(abs(seen - wanted) < 0.045, "\(speed)× frame \(n): \(seen)")
        }
        // A caption or layout edge inside the fade divides the drawing, not the fade.
        timeline.captions = [.init(text: "x", start: 0.1, end: 0.3)]
        #expect(abs(Double(Rig.color(try await Self.frame(timeline, 6), 0.05, 0.05).r) / full - 0.4) < 0.045)
    }

    /// With a transition at the join its fades are not drawn, and those at the other ends are.
    @Test(arguments: [TransitionKind.dissolve, .dip, .slide]) func aTransitionTakesThePlaceOfTheFade(_ kind: TransitionKind) async throws {
        func two(_ fades: Bool) -> RenderTimeline {
            var timeline = Self.timeline("tall") { $0.sourceOut = 1.5 }
            var next = RenderTimeline.Segment(sourceId: "wide", sourceIn: 0, sourceOut: 1.5, outputStart: 1.5)
            (next.cutID, next.transition) = ("c2", ClipTransition(kind, seconds: 0.6))
            timeline.segments.append(next)
            if fades { for i in 0...1 { timeline.segments[i].fades = ClipFades(fadeIn: 0.3, fadeOut: 0.3) } }
            return timeline
        }
        let plain = Rig.generator(try await Self.built(two(false))), faded = Rig.generator(try await Self.built(two(true)))
        for n in [20, 35, 38, 44, 45, 46, 52, 56, 70] {
            #expect(Rig.same(try await Rig.frame(plain, n), try await Rig.frame(faded, n)), "\(kind) frame \(n)")
        }
        #expect(Rig.color(try await Rig.frame(faded, 0)) == (0, 0, 0))
        #expect(Rig.color(try await Rig.frame(faded, 89), 0.1, 0.1).r < 60)
    }

    // MARK: Together with the rest

    static func everything(_ segment: inout RenderTimeline.Segment) {
        segment.orientation = .init(rotation: 10, flipX: true)
        segment.punchIn = PunchIn(scale: 1.2, x: 0.3, y: 0.4)
        segment.zoomKeyframes = [ZoomKeyframe(sourceTime: 0, scale: 1.1)]
        segment.transform = OverlayTransform(x: 0.1, y: -0.1, scale: 0.8)
        segment.fades = ClipFades(fadeIn: 1)
    }

    /// A mark is drawn around the dot, wherever that goes.
    @Test func marksStayOnTheirThing() async throws {
        let dot = Footage.dot, size = (x: 0.16, y: 0.09)
        let mark = PictureHighlight(id: "h", shape: .box, rect: .init(x: dot.x - size.x / 2, y: dot.y - size.y / 2, width: size.x, height: size.y),
                                    start: 0, draw: 0, color: "#FF00FF", width: 0.01)
        let changes: [(inout RenderTimeline.Segment) -> Void] = [
            { _ in }, { $0.orientation = .init(rotation: 90) }, { $0.orientation = .init(rotation: -12, flipY: true) },
            { $0.transform = OverlayTransform(x: -0.2, y: 0.1, scale: 0.6) }, Self.everything]
        // Steadied, the picture is moved a little differently in every frame.
        var steady = SteadySet()
        let motion = CameraMotion(aspect: 320.0 / 192, frames: (0..<120).map {
            .init(time: Double($0) / 30, run: 0, map: AffineMap(tx: 0.015 * sin(Double($0) * 0.7), ty: 0.015 * cos(Double($0) * 0.57)))
        })
        steady[cut: "c1"] = SteadyPath(motion, Stabilization())
        let path = try #require(steady[cut: "c1"])
        #expect(path.map(at: 1.5) != path.map(at: 1.3))
        for (i, (change, source, n, steady)) in changes.flatMap({ [($0, "tall", 45, SteadySet()), ($0, "phone", 45, SteadySet()), ($0, "tall", 39, steady), ($0, "tall", 45, steady)] })
            .enumerated() {
            let image = try await Self.frame(Self.timeline(source) { change(&$0); $0.highlights = [mark] }, n, steady: steady)
            let white = Self.middle(image, Self.isWhite), pink = Self.middle(image) { r, g, b in r > 170 && b > 170 && g < 100 }
            #expect(white.count > 40 && pink.count > 40, "\(i)")
            #expect(hypot(white.x - pink.x, white.y - pink.y) < 2, "\(i): \(white) \(pink)")
        }
    }

    /// Only the dot is cut out. Turned, mirrored, punched in, zoomed and placed, its matte is still exactly on it.
    @Test func theMatteStaysOnThePerson() async throws {
        let f = try Self.shared.get(), input = CutoutInput(mattes: ["tall": f.matte], background: nil)
        var timeline = Self.timeline("tall", Self.everything)
        let open = Self.middle(try await Self.frame(timeline), Self.isWhite)
        timeline.compositionSections = [CompositionSection(startMs: 0, endMs: 3000, mode: .cutout, colorHex: "#00A000")]
        let image = try await Self.frame(timeline, cutout: input), cut = Self.middle(image, Self.isWhite)
        #expect(open.count > 100 && abs(open.count - cut.count) < open.count / 4 && hypot(open.x - cut.x, open.y - cut.y) < 1, "\(open) \(cut)")
        let odd = Self.middle(image) { r, g, b in abs(r - b) > 60 }
        #expect(odd.count < 30, "nothing of the recording around it: \(odd.count)")
    }

    /// The background of a cut-out person stays where it is, whole, while the person is small and fades.
    @Test func theBackgroundStands() async throws {
        let f = try Self.shared.get(), input = CutoutInput(mattes: ["tall": f.matte], background: .video(url: f.sea, loops: true, crop: nil))
        let timeline = Self.timeline { $0.transform = OverlayTransform(scale: 0.5); $0.fades = ClipFades(fadeIn: 1) }
        let plain = try await Self.frame(Self.timeline(), cutout: input), sea = Rig.color(plain, 0.02, 0.02)
        #expect(sea.g > 170 && sea.r < 60)
        for n in [0, 15, 45] {
            let image = try await Self.frame(timeline, n, cutout: input)
            for (x, y) in [(0.02, 0.02), (0.98, 0.98), (0.3, 0.3)] { #expect(Rig.color(image, x, y) == sea, "frame \(n)") }
            let dot = Rig.color(image, 0.5 + (Footage.dot.x - 0.5) / 2, 0.5 + (Footage.dot.y - 0.5) / 2)
            #expect(n == 0 ? dot == sea : n == 45 ? dot.r > 230 : (110...165).contains(dot.r), "frame \(n): \(dot)")
        }
    }

    /// A spotlight dims the background too, so it comes and goes with the fade.
    @Test func aSpotlightDoesNotJumpWhenAFadeEnds() async throws {
        let f = try Self.shared.get(), input = CutoutInput(mattes: ["tall": f.matte], background: .video(url: f.sea, loops: true, crop: nil))
        let light = PictureHighlight(id: "h", shape: .spotlight, rect: .init(x: 0.2, y: 0.3, width: 0.2, height: 0.15), start: 0, draw: 0)
        let timeline = Self.timeline { $0.highlights = [light]; $0.fades = ClipFades(fadeIn: 1, fadeOut: 1) }
        let generator = Rig.generator(try await Self.built(timeline, cutout: input))
        func sea(_ n: Int) async throws -> Int { Rig.color(try await Rig.frame(generator, n), 0.9, 0.9).g }
        let bare = try await sea(0), dimmed = try await sea(45)
        #expect(bare - dimmed > 40, "\(bare) \(dimmed)")
        for (a, b) in [(29, 30), (60, 61)] {
            let (one, other) = (try await sea(a), try await sea(b))
            #expect(abs(one - other) < 10, "\(a): \(one) \(other)")
        }
    }

    @Test func hdrKeepsItsColours() async throws {
        let plain = Rig.color(try await Self.frame(Self.timeline("hdr")))
        for change in [{ $0.orientation = .init(rotation: 17, flipX: true) }, { $0.transform = OverlayTransform(x: 0.1, scale: 0.6) },
                       { $0.fades = ClipFades(fadeIn: 1) }] as [(inout RenderTimeline.Segment) -> Void] {
            let seen = Rig.color(try await Self.frame(Self.timeline("hdr", change)))
            #expect(max(abs(seen.r - plain.r), abs(seen.g - plain.g), abs(seen.b - plain.b)) <= 2, "\(seen) \(plain)")
        }
    }

    /// Fades are of the picture, as with overlays.
    @Test func theSoundDoesNotFade() async throws {
        let plain = try await Self.built(Self.timeline("hdr")), faded = try await Self.built(Self.timeline("hdr") { $0.fades = ClipFades(fadeIn: 1, fadeOut: 1) })
        #expect(plain.audioTracks.count == 1 && faded.audioTracks.count == 1)
        #expect(plain.audioRamps == faded.audioRamps && plain.levels == faded.levels)
    }

    @Test func aHiddenClipStaysHidden() async throws {
        let image = try await Self.frame(Self.timeline { Self.everything(&$0); $0.hidden = true })
        #expect(Self.middle(image) { r, g, b in r + g + b > 0 }.count == 0)
    }
}
