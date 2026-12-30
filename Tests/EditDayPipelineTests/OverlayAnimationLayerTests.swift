import CoreGraphics
import CoreImage
import EditDayCore
import EditDayVision
import Foundation
import ImageIO
import Testing
@testable import EditDayPipeline

/// Overlays while they are on their way in: with their other settings, as an own page, and behind a cut-out person.
@Suite(.heavyMedia, .enabled(if: hasFFmpeg)) struct OverlayAnimationLayerTests {
    /// `image` over black, moved the way `look` moves an overlay whose middle is at `center` (canvas fractions, y down).
    private static func moved(_ image: CGImage, _ look: OverlayLook, about center: CGPoint) throws -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let c = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.interpolationQuality = .high
        let x = center.x * w, y = (1 - center.y) * h
        c.draw(image, in: CGRect(x: x - x * look.scale + look.x * w, y: y - y * look.scale - look.y * h, width: w * look.scale, height: h * look.scale))
        return try #require(c.makeImage())
    }

    /// A picture with a different color everywhere, so that a camera move shows.
    private static func writePattern(to url: URL) throws {
        let c = try #require(CGContext(data: nil, width: 540, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for row in 0..<16 {
            for column in 0..<9 {
                c.setFillColor(CGColor(red: CGFloat(column) / 8, green: CGFloat(row) / 15, blue: (row + column) % 2 == 0 ? 1 : 0.2, alpha: 1))
                c.fill(CGRect(x: column * 60, y: row * 60, width: 60, height: 60))
            }
        }
        let to = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(to, try #require(c.makeImage()), nil)
        #expect(CGImageDestinationFinalize(to))
    }

    /// Halfway in, everything else set on the overlay looks as it would at that moment without the animation, only moved.
    @Test(arguments: OverlayAnimationKind.moving) func theOtherSettingsGoOnWhileItMoves(_ kind: OverlayAnimationKind) async throws {
        func still(_ change: @escaping (inout Cutaway) -> Void) async throws -> CGImage {
            let f = try OverlayAnimationTests.fixture(video: true, change)
            defer { withExtendedLifetime(f) {} }
            try Self.writePattern(to: f.dir.appendingPathComponent("assets/p.png"))
            let session = try await ProjectSession.open(f.dir, watch: false)
            try await session.setOff([.picture("c1")], off: true, name: "c1", expected: EditBase(await session.snapshot))
            return try await StillFrame.image(content: await session.content, atOutput: 36.0 / 30)
        }
        let settings: [(String, @Sendable (inout Cutaway) -> Void)] = [
            ("fades", { $0.fades = ClipFades(fadeIn: 0.4, fadeOut: 0) }),
            ("camera", { $0.camera = [CameraKeyframe(time: 0, view: CameraView(zoom: 3)), CameraKeyframe(time: 0.6, view: CameraView())] }),
            ("keyframes", { $0.transformKeyframes = [OverlayKeyframe(time: 0, transform: .init(x: 0, scale: 0.3, opacity: 0.7)),
                                                     OverlayKeyframe(time: 0.4, transform: .init(x: 0.2, scale: 0.5))] }),
            ("marks", { $0.highlights = [PictureHighlight(id: "m1", shape: .spotlight, rect: NormalizedRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2), draw: 0)] }),
        ]
        @Sendable func all(_ c: inout Cutaway) { for (_, set) in settings { set(&c) } }
        let plain = try await still(all)
        for (n, setting) in settings.enumerated() {
            let without = try await still { c in for (i, other) in settings.enumerated() where i != n { other.1(&c) } }
            #expect(HDRFootageTests.difference(plain, without) > 1.5, "\(setting.0) must show in this frame")
        }
        let animated = try await still { all(&$0); $0.animateIn = OverlayAnimation(kind, seconds: 0.4) }
        // Halfway between two keys: x 0.1, scale 0.4.
        let resting = NormalizedRect(x: 0.4, y: 0.3, width: 0.4, height: 0.4)
        let look = OverlayMotion(in: OverlayAnimation(kind, seconds: 0.4)).look(at: 0.2, duration: 2, resting: resting)
        #expect(look != .rest && look.opacity == 1)
        let wanted = try Self.moved(plain, look, about: CGPoint(x: 0.6, y: 0.5))
        #expect(HDRFootageTests.difference(wanted, animated) < 0.2, "\(kind): \(HDRFootageTests.difference(wanted, animated))")
        #expect(HDRFootageTests.difference(plain, animated) > 0.5, "\(kind) moves")
    }

    /// An own page is a whole picture: it moves with its edges, and nothing is smeared over the canvas beside it.
    @Test(arguments: [OverlayAnimationKind.slide, .scale]) func anOwnPageMovesAsAWhole(_ kind: OverlayAnimationKind) async throws {
        let f = try OverlayAnimationTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "empty") { $0.cutaways = []; return "x" }
        let page = f.sb.root.appendingPathComponent("page.html")
        try Data("""
        <!doctype html><style>html,body{margin:0;height:100%}
        body{background:linear-gradient(90deg,#f00 0 25%,#0f0 25% 50%,#ff0 50% 75%,#f0f 75%)}</style><body><script>window.ed = {render: t => {}}</script>
        """.utf8).write(to: page)
        _ = try await MotionPipeline().add(.init(html: page.path, at: 1, duration: 2), paths: f.sb.paths, projectDir: f.dir)
        try f.store.mutate(command: "animate") { $0.cutaways[0].animateIn = OverlayAnimation(kind, seconds: 0.4); return "x" }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setOff([.picture("c1")], off: true, name: "c1", expected: EditBase(await session.snapshot))
        let images = try await StillFrame.images(content: await session.content, atOutput: [32.0 / 30, 2])
        let moving = CutoutPixels(images[0]), rest = CutoutPixels(images[1]), w = moving.width, h = moving.height
        let corner = moving.rgb(w / 8, h / 40), inside = moving.rgb(w * 11 / 20, h * 3 / 5)
        #expect(rest.rgb(w / 8, h / 40).0 > 200)
        #expect(max(corner.0, corner.1, corner.2) < 20, "\(kind) beside the page: \(corner)")
        #expect(inside.0 > 200 && inside.1 > 200, "\(kind) the page: \(inside)")
    }

    /// A graphic on its way in stays behind the person where the section says so, and in front of them where not.
    @Test(arguments: [true, false]) func aMovingGraphicKeepsItsLayer(_ behind: Bool) async throws {
        let f = try OverlayAnimationTests.fixture(video: true) { $0.animateIn = OverlayAnimation(.slide, seconds: 0.4) }
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "section") { p in
            p.compositionSections = [.init(startMs: 0, endMs: 4000, mode: .cutout, colorHex: "#0000FF", graphicsBehind: behind)]
            return "section"
        }
        let source = try #require(f.store.load().sources.first)
        // The left half of the picture is the person.
        _ = try await PersonMatte.generate(source: f.dir.appendingPathComponent(source.path),
                                           to: f.dir.appendingPathComponent(try #require(MatteCache.path(for: source)))) { frame, o in
            let rect = frame.oriented(o).extent
            let half = CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)
            return CIImage(color: .white).cropped(to: half).composited(over: CIImage(color: .black).cropped(to: rect))
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        // Halfway in time: an eighth of the canvas is left above the photo.
        let image = CutoutPixels(try await StillFrame.image(session, atOutput: 1.2)), w = image.width, h = image.height
        func red(_ x: Double, _ y: Double) -> Bool {
            let p = image.rgb(Int(Double(w) * x), Int(Double(h) * y))
            return p.0 > 210 && p.1 < 45 && p.2 < 45
        }
        #expect(red(0.75, 0.5) && !red(0.75, 0.05), "beside the person, on its way")
        let person = [0.2, 0.35, 0.5, 0.65, 0.8].map { red(0.25, $0) }
        #expect(behind ? person.contains(false) : person.allSatisfy { $0 }, "\(person)")
    }
}
