import AVFoundation
import EditDayCore
import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline

/// Split screens through the session, `eday` and the whole render.
@Suite(.heavyMedia) struct SplitScreenTests {
    /// Clips c1 to c3 of one second; a photo over 0.4–2.4 s and, with `card`, a text card over 2.5–2.9 s.
    static func fixture(card: Bool = false) throws -> SessionFixture {
        let f = try TransitionTests.fixture()
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try TimelineE2EProject.writePNG(to: f.dir.appendingPathComponent("assets/p.png"), width: 1200, height: 800)
        try f.store.mutate(command: "test") { p in
            var c = Cutaway(id: "k1", start: .t(1), end: .t(3), kind: .photo, asset: "assets/p.png")
            c.manualRange = 0.4...2.4
            p.cutaways = [c]
            if card {
                var c = Cutaway(id: "k2", start: .t(1), end: .t(3), kind: .motion, asset: "assets/motion/none.mov",
                                params: .object(["template": .string("text-card"), "values": .object(["text": .string("Hi")])]))
                (c.manualRange, c.lane) = (2.5...2.9, 1)
                p.cutaways.append(c)
            }
            return "overlays"
        }
        return f
    }

    @Test func throughEday() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir), start = try f.store.load()
        func clip() throws -> Cutaway { try f.store.load().cutaways[0] }
        func settings() async throws -> [String: JSONValue] { try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == "k1" }?.settings ?? [:] }
        func set(_ text: String) async throws {
            var fields: [AgentField] = []
            for part in text.split(separator: " ") { fields.append(try AgentField(String(part))) }
            _ = try await edits.set("k1", fields)
        }
        let made = try await edits.split("k1", .top, share: 0.4, gap: 0.01)
        #expect(try clip().placement == .top && clip().split == SplitSettings(share: 0.4, gap: 0.01))
        #expect(made.lines.first?.hasPrefix("set k1 placement=top share=0.4 gap=0.01") == true && made.version == start.version + 1)
        #expect(try await settings() == ["placement": .string("top"), "share": .number(0.4), "gap": .number(0.01)])
        try await set("placement=bottom")
        #expect(try clip().split?.share == 0.4, "the share stays")
        try await set("share=0.5 gap=0")
        #expect(try clip().split == nil && clip().placement == .bottom)
        // A place on the whole picture is not one in a part, unless it is given with it.
        try await set("placement=full scale=0.5 y=0.2")
        try await set("placement=top")
        #expect(try clip().transform == nil)
        try await set("placement=full")
        try await set("placement=top scale=1.2")
        #expect(try clip().transform?.scale == 1.2)
        for wrong in ["share=0.9", "gap=0.5", "placement=pip", "placement=full share=0.4"] {
            await #expect(throws: PipelineError.self, "\(wrong)") { try await set(wrong) }
        }
        _ = try await edits.split("k1", nil)
        #expect(try clip().placement == .full)
        await #expect(throws: PipelineError.self) { try await set("share=0.4") }
        await #expect(throws: PipelineError.self) { try await edits.split("V1:c1", .top) }
        await #expect(throws: PipelineError.self) { try await edits.split("k9", .top) }

        let session = try await ProjectSession.open(f.dir, watch: false), before = await session.snapshot
        try await session.setSplit(id: "k1", side: .bottom, settings: .init(share: 0.3), expected: EditBase(before))
        #expect(await session.content.timeline.split(at: 1)?.side == .bottom)
        #expect(await session.snapshot.version == before.version + 1)
        _ = try await session.undo()
        #expect(await session.content.timeline.split(at: 1) == nil)
        await #expect(throws: PipelineError.self) { try await session.setSplit(id: "k1", side: .top, settings: .init(share: 0.1), expected: EditBase(await session.snapshot)) }
    }

    /// Captions sit on the seam, inside every platform's safe zone; the others stay where they were.
    @Test func captionsOnTheSeam() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), usual = CaptionBounds.normalized(content: await session.content)
        for share in [0.3, 0.5, 0.7] {
            try await session.setSplit(id: "k1", side: .top, settings: .init(share: share, gap: 0.01), expected: EditBase(await session.snapshot))
            let content = await session.content, bounds = CaptionBounds.normalized(content: content), seam = try #require(content.timeline.split(at: 1)?.seam)
            for (caption, (rect, old)) in zip(content.timeline.captions, zip(bounds, usual)) {
                if content.timeline.seam(of: caption) == nil { #expect(rect == old) } else { #expect(abs(rect.midY - seam) < 0.002, "\(share) \(rect)") }
            }
            #expect(content.timeline.captions.contains { content.timeline.seam(of: $0) != nil })
            for platform in try PlatformLoader.loadAll() {
                #expect(CaptionSafeZoneNavigation.violations(captions: content.captions, bounds: bounds, platform: platform).isEmpty, "\(share) \(platform.id)")
            }
        }
    }

    /// A graphic is laid out for its part and drawn again when that changes; one on the whole picture keeps its drawing.
    @Test func graphicsAreDrawnForTheirPart() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let inputs = try await ProjectSession.open(f.dir, watch: false).content.inputs
        func piece(_ side: SplitSide?, _ settings: SplitSettings = SplitSettings()) throws -> MotionPiece {
            var c = Cutaway(id: "m", start: .t(1), end: .t(2), kind: .motion,
                            params: .object(["template": .string("text-card"), "values": .object(["text": .string("Hi")])]))
            c.manualRange = 1...2
            c.setSplit(side, settings)
            return try MotionPieces.resolve(c, inputs: inputs, projectDir: f.dir, templates: MotionRenderers.templatesDirectory, backend: "test")
        }
        let whole = try piece(nil), top = try piece(.top), low = try piece(.top, .init(share: 0.3))
        #expect((whole.spec.width, whole.spec.height) == (1080, 1920) && (top.spec.width, top.spec.height) == (1080, 960))
        #expect((low.spec.width, low.spec.height) == (1080, 576))
        #expect(Set([whole.hash, top.hash, low.hash, try piece(.bottom).hash]).count == 4)
        let bottom = try piece(.bottom).spec.safeBox
        #expect(top.spec.safeBox.y > 0.2 && top.spec.safeBox.maxY < 0.95 && bottom.y > 0.05)
    }

    @Test(.enabled(if: hasFFmpeg), arguments: ["split", "set"]) func theFaceStaysInTheSpeakersPart(_ command: String) async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mp4"), seconds: 6)
        #expect(FaceCache.files(try await ProjectSession.open(f.dir, watch: false).content.inputs).isEmpty, "nothing is looked for without a split")
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) {
            let edits = AgentEdits(projectDir: f.dir)
            return command == "split" ? try await edits.split("k1", .top) : try await edits.set("k1", [AgentField("placement=top")])
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let content = await session.content
        #expect(!FaceCache.isMissing(content.inputs) && FaceCache.existing(content.inputs).count == 3)
        for time in [0.6, 1.3, 2.2] {
            let face = try #require(WideFilm.faces(in: Self.lowerHalf(try await StillFrame.image(content: content, atOutput: time))).first, "at \(time)")
            #expect((0.25...0.75).contains(face.midX) && (0.2...0.6).contains(face.midY), "at \(time): \(face)")
        }
        // Outside the split nothing follows a face: this one is out of the middle.
        #expect(try #require(content.timeline.segments.first).followsFace == nil)
        try await session.setClipPicture(ids: ["c2"], ClipPictureChange(fits: true), expected: nil)
        #expect(FaceCache.existing(await session.content.inputs).count == 2, "a clip shown whole needs no face")
    }

    static func lowerHalf(_ image: CGImage) -> CGImage {
        image.cropping(to: CGRect(x: 0, y: image.height / 2 + 30, width: image.width, height: image.height / 2 - 30)) ?? image
    }

    /// The still (`eday frame`), the player and the exported file show the same picture, seam, captions, card and transition included.
    @Test(.enabled(if: hasFFmpeg)) func previewStillAndExportAgree() async throws {
        let f = try Self.fixture(card: true)
        defer { withExtendedLifetime(f) {} }
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mp4"), seconds: 6)
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) { try await edits.split("k1", .top, share: 0.4, gap: 0.01) }
        _ = try await edits.split("k2", .bottom)
        _ = try await edits.set("k1", [try AgentField("animateIn=slide up 0.4")])
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setTransitions(into: ["c2"], TransitionChange(kind: .slide, seconds: 0.4), expected: EditBase(await session.snapshot))
        let file = f.dir.appendingPathComponent("drawn.mp4"), content = await session.content
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: file, projectDir: f.dir)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        let frames = [11, 12, 17, 29, 45, 71, 72, 74, 75, 80, 88]
        for (n, still) in zip(frames, try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })) {
            let off = HDRFootageTests.difference(still, try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image)
            #expect(off < 3, "frame \(n): \(off)")
        }
        for (time, image) in try await TransitionTests.played(session, at: [0.5, 0.95, 1.5, 2.7]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image)
            #expect(off < 1, "player at \(time): \(off)")
        }
    }
}
