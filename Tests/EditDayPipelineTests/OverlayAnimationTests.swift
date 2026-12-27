import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline

/// In and out animations of overlays through the session, `eday` and the whole render.
@Suite struct OverlayAnimationTests {
    /// One clip of 5 s with a red photo from 1 to 3 s.
    static func fixture(video: Bool = false, _ change: (inout Cutaway) -> Void = { _ in }) throws -> SessionFixture {
        let f = try SessionFixture(video: video)
        // No captions over the picture that is measured.
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try TimelineE2EProject.writePNG(to: f.dir.appendingPathComponent("assets/p.png"), width: 1080, height: 1920)
        var c = Cutaway(id: "k1", start: .t(1), end: .t(3), kind: .photo, asset: "assets/p.png")
        c.manualRange = 1...3
        change(&c)
        let overlay = c
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 5.5)]
            p.cutaways = [overlay]
            return "overlay"
        }
        return f
    }

    @Test func oneUndoStepEach() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), start = await session.snapshot
        func base() async -> EditBase { EditBase(await session.snapshot) }
        let after = try await session.setOverlayAnimation(id: "k1", .in, OverlayAnimationChange(kind: .slide, direction: .left), expected: base())
        #expect(after.version == start.version + 1 && after.project.cutaways[0].animateIn == OverlayAnimation(.slide, direction: .left))
        try await session.setOverlayAnimation(id: "k1", .out, OverlayAnimationChange(kind: .pop, seconds: 0.5), expected: base())
        #expect(await session.content.timeline.cutaways[0].motionInOut == OverlayMotion(in: OverlayAnimation(.slide, direction: .left), out: OverlayAnimation(.pop, seconds: 0.5)))
        #expect(try await session.undo().project.cutaways[0].animateOut == nil)
        #expect(try await session.undo().project.cutaways == start.project.cutaways)
        for change in [OverlayAnimationChange(kind: .unknown("swirl")), OverlayAnimationChange(kind: .pop, seconds: 5)] {
            await #expect(throws: PipelineError.self) { try await session.setOverlayAnimation(id: "k1", .in, change, expected: base()) }
        }
        await #expect(throws: PipelineError.self) { try await session.setOverlayAnimation(id: "k1", .in, nil, expected: base()) }
        await #expect(throws: PipelineError.self) { try await session.setOverlayAnimation(id: "k1", .in, .init(kind: .pop), expected: EditBase(after)) }
    }

    @Test func throughEday() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir)
        func set(_ fields: String...) async throws { _ = try await edits.set("k1", fields.map { try AgentField($0) }) }
        func settings() async throws -> [String: JSONValue] {
            try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == "k1" }?.settings ?? [:]
        }
        try await set("animateIn=slide", "animateOut=0.5 POP", "fadeIn=0.2")
        var now = try await settings()
        #expect(now["animateIn"] == .string("slide up 0.4 s") && now["animateOut"] == .string("pop 0.5 s"))
        // What it prints can be given back, and the words that are left out stay.
        try await set("animateIn=slide left 0.8 s")
        try await set("animateIn=0.6")
        #expect(try await settings()["animateIn"] == .string("slide left 0.6 s"))
        try await set("animateIn=none", "animateOut=none")
        now = try await settings()
        #expect(now["animateIn"] == nil && now["fadeIn"] == .number(0.2))
        for bad in ["fade", "wobble", "pop up", "up", "0.5", "slide 9", "slide pop"] {
            await #expect(throws: PipelineError.self, "\(bad)") { try await set("animateIn=" + bad) }
        }
        try f.store.mutate(command: "newer") { $0.cutaways[0].animateIn = OverlayAnimation(.unknown("swirl"), seconds: 1); return "x" }
        #expect(try await settings()["animateIn"]?.stringValue?.contains("not drawn") == true)
        try await set("name=Red")
        #expect(try f.store.load().cutaways[0].animateIn?.kind == .unknown("swirl"))
    }

    @Test func copiesKeepThem() async throws {
        let f = try Self.fixture { ($0.animateIn, $0.animateOut) = (OverlayAnimation(.slide), OverlayAnimation(.pop)) }
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let copied = try await session.copyOverlays(ids: ["k1"])
        _ = try await session.pasteOverlays(copied, at: 0, lane: 1, expected: EditBase(await session.snapshot))
        try await session.applyPrecision(.duplicateGraphic("k1", startFrame: 90), base: EditBase(await session.snapshot))
        let all = await session.snapshot.project.cutaways
        #expect(all.count == 3 && all.allSatisfy { $0.animateIn?.kind == .slide && $0.animateOut?.kind == .pop })
        // Footage under it that runs at another speed changes neither length.
        try await session.setCutSpeed(ids: ["c1"], speed: 2, expected: EditBase(await session.snapshot))
        #expect(await session.snapshot.project.cutaways.allSatisfy { $0.animateIn == OverlayAnimation(.slide) })
    }

    @Test(.enabled(if: hasFFmpeg)) func aReversedVideoComesInAndGoesOutTheSame() async throws {
        let f = try Self.fixture(video: true) {
            ($0.kind, $0.lane, $0.asset) = (.video, -1, "assets/k.mp4")
            ($0.animateIn, $0.animateOut) = (OverlayAnimation(.slide), OverlayAnimation(.pop))
        }
        defer { withExtendedLifetime(f) {} }
        try FileManager.default.copyItem(at: f.dir.appendingPathComponent("media/a.mp4"), to: f.dir.appendingPathComponent("assets/k.mp4"))
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.reverseClips([.graphic("k1")])
        let c = await session.snapshot.project.cutaways[0]
        #expect(c.asset != "assets/k.mp4" && c.animateIn == OverlayAnimation(.slide) && c.animateOut == OverlayAnimation(.pop))
    }

    /// Which pixels are the red photo.
    static func red(_ image: CGImage) throws -> (share: Double, top: Double) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        try px.withUnsafeMutableBytes { bytes in
            let c = try #require(CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let hits = (0..<w * h).filter { px[$0 * 4] > 240 && px[$0 * 4 + 1] < 60 && px[$0 * 4 + 2] < 60 }
        return (Double(hits.count) / Double(w * h), Double((hits.first ?? w * h) / w) / Double(h))
    }

    /// Frames 30…89 show the photo; 0.4 s = 12 frames at each end. The video is hidden, so only the photo is red.
    @Test(.enabled(if: hasFFmpeg), arguments: OverlayAnimationKind.known) func startMiddleRestAndEnd(_ kind: OverlayAnimationKind) async throws {
        let f = try Self.fixture(video: true) { $0.transform = OverlayTransform(scale: 0.5) }
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setOff([.picture("c1")], off: true, name: "c1", expected: EditBase(await session.snapshot))
        let frames = [29, 30, 34, 42, 60, 78, 86, 89, 90]
        func stills() async throws -> [CGImage] { try await StillFrame.images(content: await session.content, atOutput: frames.map { Double($0) / 30 }) }
        let plain = try await stills()
        for end in OverlayEnd.allCases {
            try await session.setOverlayAnimation(id: "k1", end, OverlayAnimationChange(kind: kind, seconds: 0.4), expected: EditBase(await session.snapshot))
        }
        let moving = try await stills(), shares = try moving.map(Self.red)
        for i in [0, 3, 4, 5, 8] {
            let (a, b) = (try #require(plain[i].dataProvider?.data), try #require(moving[i].dataProvider?.data))
            #expect(a as Data == b as Data, "\(kind) at rest, frame \(frames[i])")
        }
        #expect(abs(shares[4].share - 0.25) < 0.02)
        switch kind {
        case .slide:
            #expect(shares[1].share < 0.001 && abs(shares[7].top - 0.79) < 0.05, "\(shares)")
            // A third of the way in time: (2/3)³ of the distance of 0.75 is left.
            #expect(abs(shares[2].top - 0.472) < 0.01 && abs(shares[6].top - 0.472) < 0.01, "\(shares)")
        case .pop:
            #expect(shares[1].share == 0 && ReverseClipsTests.difference(plain[1], moving[1]) > 1)
            #expect(ReverseClipsTests.difference(plain[2], moving[2]) > 0.3 && ReverseClipsTests.difference(plain[6], moving[6]) > 0.3)
        case .scale:
            #expect(shares[1].share == 0 && abs(shares[2].share - 0.25 * 0.495) < 0.01 && abs(shares[6].share - 0.25 * 0.495) < 0.01, "\(shares)")
        case .unknown: break
        }
    }

    /// Together with everything else that is set on an overlay, and past the limits of a transform.
    @Test(.enabled(if: hasFFmpeg), arguments: OverlayAnimationKind.known) func goesWithTheOtherSettings(_ kind: OverlayAnimationKind) async throws {
        func still(_ frame: Double, _ change: @escaping (inout Cutaway) -> Void) async throws -> CGImage {
            let f = try Self.fixture(video: true, change)
            defer { withExtendedLifetime(f) {} }
            return try await StillFrame.image(content: await ProjectSession.open(f.dir, watch: false).content, atOutput: frame / 30)
        }
        func full(_ c: inout Cutaway) {
            c.fades = ClipFades(fadeIn: 1, fadeOut: 0)
            c.camera = [CameraKeyframe(time: 0, view: CameraView(zoom: 2)), CameraKeyframe(time: 2, view: CameraView())]
            c.transformKeyframes = [OverlayKeyframe(time: 0, transform: .init(x: 0.3, scale: 0.6)), OverlayKeyframe(time: 2, transform: .init(x: -0.3, scale: 0.8))]
            c.highlights = [PictureHighlight(id: "m1", rect: NormalizedRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2), start: 0, end: 2)]
        }
        let plain = try await still(60) { full(&$0) }
        let animated = try await still(60) { full(&$0); $0.animateIn = OverlayAnimation(kind); $0.animateOut = OverlayAnimation(kind) }
        #expect(ReverseClipsTests.difference(plain, animated) == 0)
        // Larger than a transform may be: the picture must not fall back to its own size.
        let big = try await still(39) { $0.transform = OverlayTransform(scale: 4); $0.animateIn = OverlayAnimation(kind, seconds: 0.4) }
        #expect(try Self.red(big).share > (kind == .slide ? 0.9 : 0.99))
        // Hidden stays hidden.
        let base = try await still(31) { $0.hidden = true }
        #expect(ReverseClipsTests.difference(base, try await still(31) { $0.hidden = true; $0.animateIn = OverlayAnimation(kind) }) == 0)
    }

    /// The still (`eday frame`), the player and the exported file show the same picture at the same time.
    @Test(.enabled(if: hasFFmpeg), arguments: OverlayAnimationKind.known) func previewStillAndExportAgree(_ kind: OverlayAnimationKind) async throws {
        let f = try Self.fixture(video: true) { ($0.animateIn, $0.animateOut) = (OverlayAnimation(kind, seconds: 0.4), OverlayAnimation(kind, seconds: 0.4)) }
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), content = await session.content
        let file = f.dir.appendingPathComponent("drawn.mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: file, projectDir: f.dir)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frames = [30, 32, 35, 39, 60, 80, 85, 88]
        for (n, still) in zip(frames, try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })) {
            let off = HDRFootageTests.difference(still, try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image)
            #expect(off < 3, "\(kind) frame \(n): \(off)")
        }
        // Without the footage: on a busy Mac a player that has just jumped can still have the footage of where it was, under the
        // right overlay (`TransitionTests` compares footage).
        try await session.setOff([.picture("c1")], off: true, name: "c1", expected: EditBase(await session.snapshot))
        let alone = await session.content
        for (time, image) in try await TransitionTests.played(session, at: [1.1, 2, 2.8]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: alone, atOutput: time), image)
            #expect(off < 1, "\(kind) player at \(time): \(off)")
        }
    }

    /// A text card's own fade gives way to the animation, and its cached drawing is only made again when it has one.
    @Test func textCardsLeaveOutTheirOwnFade() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let inputs = try await ProjectSession.open(f.dir, watch: false).content.inputs
        func piece(backdrop: String = "none", template: String = "text-card", _ change: (inout Cutaway) -> Void = { _ in }) throws -> MotionPiece {
            var c = Cutaway(id: "m", start: .t(1), end: .t(2), kind: .motion,
                            params: .object(["template": .string(template), "backdrop": .string(backdrop), "values": .object(["text": .string("Hi")])]))
            c.manualRange = 1...2
            change(&c)
            return try MotionPieces.resolve(c, inputs: inputs, projectDir: f.dir, templates: MotionRenderers.templatesDirectory, backend: "test")
        }
        let plain = try piece()
        #expect(plain.spec.skipStart == nil && plain.spec.skipEnd == nil)
        let json = String(decoding: try JSONEncoder().encode(plain.spec), as: UTF8.self)
        #expect(!json.contains("skip"), "old drawings keep their name")
        let slid = try piece { $0.animateIn = OverlayAnimation(.slide) }
        #expect(slid.spec.skipStart == 0.3 && slid.spec.skipEnd == nil && slid.hash != plain.hash && slid.spec.duration == 1)
        #expect(try piece { $0.animateIn = OverlayAnimation(.pop, seconds: 1) }.hash == slid.hash)
        #expect(try piece { $0.animateIn = OverlayAnimation(.unknown("swirl")) }.hash == plain.hash)
        // With a backdrop the fade stays, so that it does not appear at once.
        #expect(try piece(backdrop: "scrim") { $0.animateIn = OverlayAnimation(.slide) }.spec.skipStart == nil)

        let url = f.dir.appendingPathComponent("card.mov")
        var spec = try piece { ($0.animateIn, $0.animateOut) = (OverlayAnimation(.slide), OverlayAnimation(.slide)) }.renderSpec
        (spec.width, spec.height, spec.duration) = (270, 480, 0.4)
        _ = try await MotionRenderers.default().render(spec, to: url, progress: nil)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var bright: [Int] = []
        for n in [0, 6, 11] {
            let image = try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image
            bright.append(Int(try Self.white(image)))
        }
        #expect(bright[1] > 50 && abs(bright[0] - bright[1]) <= bright[1] / 20 && abs(bright[2] - bright[1]) <= bright[1] / 20, "\(bright)")
    }

    private static func white(_ image: CGImage) throws -> Double {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        try px.withUnsafeMutableBytes { bytes in
            let c = try #require(CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var count = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i] > 235 && px[i + 1] > 235 && px[i + 3] > 235 { count += 1 }
        return Double(count)
    }
}
