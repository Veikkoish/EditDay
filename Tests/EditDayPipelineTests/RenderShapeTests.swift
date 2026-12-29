import AVFoundation
import EditDayCore
import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline

/// The shape of the video through the session, `eday` and the whole render.
@Suite(.heavyMedia) struct RenderShapeTests {
    @Test func throughEday() async throws {
        let f = try SplitScreenTests.fixture(card: true)
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir), start = try f.store.load()
        #expect(try await edits.format().lines == ["9:16, 1080×1920, 30 fps"])
        #expect(try await edits.format(FormatEdit(shape: .vertical)).version == start.version, "nothing to change")
        let plan = try await edits.format(FormatEdit(shape: .wide), dryRun: true)
        #expect(plan.version == start.version && plan.lines.first == "would become 16:9, 1920×1080, 30 fps")
        #expect(try f.store.load() == start)

        let session = try await ProjectSession.open(f.dir, watch: false), before = await session.snapshot
        let saved = try await session.setFormat(FormatEdit(shape: .square), expected: EditBase(before))
        #expect(saved.snapshot.version == before.version + 1 && saved.change.redrawn == ["k2"])
        await #expect(throws: PipelineError.self) { try await session.setFormat(FormatEdit(shape: .square), expected: EditBase(await session.snapshot)) }
        await #expect(throws: PipelineError.self, "a stale base") { try await session.setFormat(FormatEdit(shape: .wide), expected: EditBase(before)) }
        _ = try await session.undo()
        #expect(await session.content.inputs.project.format == .vertical1080)
        #expect(await session.content.inputs.project.cutaways == start.cutaways)
    }

    /// The style of the captions says the same in every shape; only what is drawn differs. A height of its own is kept as it is.
    @Test func captionsInEveryShape() async throws {
        let f = try SplitScreenTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), old = await session.content
        var heights: [CanvasShape: Double] = [.vertical: CaptionBounds.normalized(content: old)[0].height * 1920]
        for shape in CanvasShape.allCases.dropFirst() {
            let content = try await session.setFormat(FormatEdit(shape: shape), expected: EditBase(await session.snapshot)).snapshot
            let now = await session.content, bounds = CaptionBounds.normalized(content: now)
            #expect(content.project.captions == old.inputs.project.captions, "no height is written down")
            #expect(now.inputs.style.size == old.inputs.style.size && now.inputs.style.centerY > old.inputs.style.centerY)
            #expect(bounds.allSatisfy { $0.x >= 0.05 && $0.maxX <= 0.95 && $0.y >= 0.05 && $0.maxY <= 0.95 })
            heights[shape] = bounds[0].height * Double(now.timeline.height)
            #expect(now.captions.map(\.text) == old.captions.map(\.text))
        }
        for (shape, height) in heights { #expect(abs(height - heights[.vertical]!) < 2.5, "\(shape): \(height)") }
    }

    /// Cards of upright videos must not all be drawn again after an update: this is the name of one made before there were shapes.
    @Test func graphicsKeepTheirDrawing() async throws {
        let f = try SplitScreenTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        func piece(_ params: [String: JSONValue]) async throws -> MotionPiece {
            var c = Cutaway(id: "m", start: .t(1), end: .t(2), kind: .motion, params: .object(params))
            c.manualRange = 1...2
            return try MotionPieces.resolve(c, inputs: await session.content.inputs, projectDir: f.dir, templates: MotionRenderers.templatesDirectory, backend: "test")
        }
        let card: [String: JSONValue] = ["template": .string("text-card"), "values": .object(["text": .string("Hi"), "size": .number(120)])]
        let upright = try await piece(card), inputs = await session.content.inputs
        #expect(try upright.spec.values["size"] == .number(120) && upright.spec.safeBox == SafeArea.motionBox(captionPlacement: inputs.captionPlacement,
            style: inputs.style, platforms: try PlatformLoader.loadAll()))
        try "<p>plain".write(to: f.dir.appendingPathComponent("assets/own.html"), atomically: true, encoding: .utf8)
        try "<script>edHost.safeBox".write(to: f.dir.appendingPathComponent("assets/fits.html"), atomically: true, encoding: .utf8)
        try f.store.mutate(command: "test") { p in
            for name in ["own", "fits"] { p.cutaways.append(Cutaway(id: name, start: .t(1), end: .t(2), kind: .motion, params: .object(["html": .string("assets/\(name).html")]))) }
            return "pages"
        }
        await session.reloadContent()
        let change = try await session.setFormat(FormatEdit(shape: .wide), expected: EditBase(await session.snapshot)).change
        #expect(change.fitted == ["own"] && change.redrawn == ["fits"])
        let wide = try await piece(card)
        #expect((wide.spec.width, wide.spec.height) == (1920, 1080) && wide.spec.values["size"] == .number(67.5) && wide.hash != upright.hash)
        let clips = await session.content.inputs.project.cutaways
        let own = try await piece(try #require(clips.first { $0.id == "own" }?.params?.objectValue))
        #expect((own.spec.width, own.spec.height) == (1080, 1920) && own.spec.safeBox == .full)
        // Written anew to fit any size, it is given the video's.
        try "<script>edHost.safeBox".write(to: f.dir.appendingPathComponent("assets/own.html"), atomically: true, encoding: .utf8)
        await session.reloadContent()
        #expect(await session.content.inputs.project.cutaways.first { $0.id == "own" }?.ownSize == nil)
    }

    @Test func newProjects() async throws {
        let sb = try Sandbox()
        defer { withExtendedLifetime(sb) {} }
        let plain = try NewProject(paths: sb.paths).run(name: "plain"), wide = try NewProject(paths: sb.paths).run(name: "wide", format: FormatEdit(shape: .wide))
        #expect(plain.format == "9:16, 1080×1920, 30 fps" && wide.format == "16:9, 1920×1080, 30 fps")
        let project = try ProjectStore(directory: URL(fileURLWithPath: wide.path)).load()
        #expect(project.format == Format.vertical1080.shaped(.wide) && project.captions.centerY == nil)
        #expect(try Status().run(projectDir: URL(fileURLWithPath: wide.path)).format == wide.format)
    }

    /// The still (`eday frame`), the player and the exported file agree in every shape, with captions, a photo, a split screen, a card and
    /// a transition; the speaker's face is in the picture.
    @Test(.enabled(if: hasFFmpeg), arguments: CanvasShape.allCases) func previewStillAndExportAgree(_ shape: CanvasShape) async throws {
        let f = try SplitScreenTests.fixture(card: true)
        defer { withExtendedLifetime(f) {} }
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mp4"), seconds: 6)
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) {
            _ = try await edits.split("k1", .top, share: 0.4, gap: 0.01)
            return try await edits.format(FormatEdit(shape: shape))
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setTransitions(into: ["c2"], TransitionChange(kind: .slide, seconds: 0.4), expected: EditBase(await session.snapshot))
        let file = f.dir.appendingPathComponent("drawn.mp4"), content = await session.content
        let made = try await RenderProject(paths: f.sb.paths).run(preview: true, out: file, projectDir: f.dir), size = Format.vertical1080.shaped(shape).previewSize
        #expect((made.width, made.height) == (size.width, size.height))
        let asset = AVURLAsset(url: file), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: size.width, height: size.height))
        let generator = AVAssetImageGenerator(asset: asset)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        let frames = [11, 12, 29, 45, 72, 75, 80]
        for (n, still) in zip(frames, try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })) {
            #expect((still.width, still.height) == (size.width, size.height))
            let off = HDRFootageTests.difference(still, try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image)
            #expect(off < 3, "frame \(n): \(off)")
        }
        for (time, image) in try await TransitionTests.played(session, at: [0.5, 1.5, 2.7]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image)
            #expect(off < 1, "player at \(time): \(off)")
        }
        // Split, the speaker is framed for the rest of the picture.
        let whole = try await StillFrame.image(content: content, atOutput: 1.3), split = try #require(content.timeline.split(at: 1.3))
        #expect(split.side == (shape == .wide ? .left : .top))
        let (box, w, h) = (split.speaker, Double(whole.width), Double(whole.height))
        let part = try #require(whole.cropping(to: CGRect(x: box.x * w, y: box.y * h, width: box.width * w, height: box.height * h)))
        let face = try #require(WideFilm.faces(in: part).first)
        #expect((0.2...0.8).contains(face.midX), "\(face)")
    }

    /// The file itself, at full size.
    @Test(.enabled(if: hasFFmpeg)) func exportsWide() async throws {
        let f = try SplitScreenTests.fixture()
        defer { withExtendedLifetime(f) {} }
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mp4"), seconds: 6)
        _ = try await AgentEdits(projectDir: f.dir).format(FormatEdit(shape: .wide))
        let made = try await RenderProject(paths: f.sb.paths).run(projectDir: f.dir)
        let track = try #require(try await AVURLAsset(url: f.dir.appendingPathComponent(made.file)).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 1920, height: 1080) && (made.width, made.height) == (1920, 1080))
        #expect(try await track.load(.nominalFrameRate).rounded() == 30)
    }

    /// The file has the rate and as many frames as the video is long; the still, the player and the file agree at frames only that rate has.
    @Test(.enabled(if: hasFFmpeg), arguments: [FrameRate.fps25, .fps60]) func otherRates(_ rate: FrameRate) async throws {
        let f = try SplitScreenTests.fixture(card: true)
        defer { withExtendedLifetime(f) {} }
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mp4"), seconds: 6)
        let fps = rate.rawValue, edits = AgentEdits(projectDir: f.dir)
        let lines = try await edits.format(FormatEdit(rate: rate)).lines
        #expect(lines.first?.hasPrefix("9:16, 1080×1920, \(rate.title) fps") == true && lines.contains("1 graphic is drawn again."), "\(lines)")
        let session = try await ProjectSession.open(f.dir, watch: false), last = 3 * Int(fps)
        try await session.setTransitions(into: ["c2"], TransitionChange(kind: .slide, seconds: 0.4), expected: EditBase(await session.snapshot))
        // One frame off the end, by the grid of the new rate.
        _ = try await session.applyPrecision(.trim(.picture("c3"), .end, last - 1), base: EditBase(await session.snapshot))
        let content = await session.content, file = f.dir.appendingPathComponent("drawn.mp4")
        #expect(abs(try #require(content.timeline.segments.last).outputEnd - Double(last - 1) / fps) < 1e-9)
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: file, projectDir: f.dir)
        let asset = AVURLAsset(url: file), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(abs(Double(try await track.load(.nominalFrameRate)) - fps) < 0.1)
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output); reader.startReading()
        let count = await withTaskExecutorPreference(ReaderThreads.shared) {
            var count = 0
            while let sample = output.copyNextSampleBuffer() { count += sample.numSamples }
            return count
        }
        #expect(count == Int((content.timeline.duration * fps).rounded()))
        let generator = AVAssetImageGenerator(asset: asset)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        let frames = [0.39, 0.5, 0.93, 1.03, 1.5, 2.6].map { Int(($0 * fps).rounded()) }
        for (n, still) in zip(frames, try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / fps })) {
            let off = HDRFootageTests.difference(still, try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: CMTimeScale(fps))).image)
            #expect(off < 3, "frame \(n): \(off)")
        }
        for (time, image) in try await TransitionTests.played(session, at: [0.5, 1.5]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image)
            #expect(off < 1, "player at \(time): \(off)")
        }
    }

    /// 4K changes the file, not the project: same picture, more pixels, graphics and captions drawn at that size, and the export the
    /// project publishes stays the usual one.
    @Test(.enabled(if: hasFFmpeg), arguments: [(CanvasShape.vertical, FrameRate.fps30), (.wide, .fps60)])
    func exports4K(shape: CanvasShape, rate: FrameRate) async throws {
        let f = try SplitScreenTests.fixture(card: true)
        defer { withExtendedLifetime(f) {} }
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mp4"), seconds: 6)
        _ = try await AgentEdits(projectDir: f.dir).split("k1", .top)
        if shape != .vertical { _ = try await AgentEdits(projectDir: f.dir).format(FormatEdit(shape: shape, rate: rate)) }
        let render = RenderProject(paths: f.sb.paths)
        // Any first render notes the graphics' files in the project; what the export itself does is looked at after that.
        _ = try await MotionPipeline().ensureRendered(projectDir: f.dir)
        // Exported in 4K only, a project has nothing to publish; and the usual export after it is what is published.
        let project = try f.store.load(), large = try await render.run(projectDir: f.dir, size: .uhd)
        #expect(!FileManager.default.fileExists(atPath: f.dir.appendingPathComponent(RenderProject.recordFile).path))
        #expect(throws: PublishError.self) { try RenderSource.resolve(projectDir: f.dir) }
        let usual = try await render.run(projectDir: f.dir)
        #expect(try RenderSource.resolve(projectDir: f.dir).file.lastPathComponent == URL(fileURLWithPath: usual.file).lastPathComponent)
        #expect(try f.store.load() == project && large.file != usual.file && large.file.hasSuffix("-4k.mp4"))
        let (width, height) = shape == .vertical ? (2160, 3840) : (3840, 2160), fps = Double(rate.rawValue)
        #expect((large.width, large.height) == (width, height) && large.notes?.contains { $0.hasPrefix("4K: ") } == true)
        #expect(large.captions == usual.captions && large.cutaways == usual.cutaways && abs(large.seconds - usual.seconds) < 1e-6)
        func frame(_ file: String, _ time: Double) async throws -> CGImage {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: f.dir.appendingPathComponent(file)))
            (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
            return try await generator.image(at: CMTime(value: CMTimeValue((time * fps).rounded()), timescale: CMTimeScale(fps))).image
        }
        let track = try #require(try await AVURLAsset(url: f.dir.appendingPathComponent(large.file)).loadTracks(withMediaType: .video).first)
        #expect(abs(Double(try await track.load(.nominalFrameRate)) - fps) < 0.5)
        for time in [0.2, 1.3, 2.7] {
            let (a, b) = (try await frame(usual.file, time), try await frame(large.file, time))
            #expect((b.width, b.height) == (width, height))
            let off = HDRFootageTests.difference(Self.scaled(a, width / 4, height / 4), Self.scaled(b, width / 4, height / 4))
            #expect(off < 2, "same picture at \(time): \(off)")
        }
        // The card at 2.7 s: an enlarged one has softer edges than one drawn at this size.
        let drawn = Self.sharpness(try await frame(large.file, 2.7)), enlarged = Self.sharpness(Self.scaled(try await frame(usual.file, 2.7), width, height))
        #expect(drawn > enlarged * 1.15, "\(drawn) against \(enlarged)")
        await #expect(throws: PipelineError.self) { try await render.run(preview: true, projectDir: f.dir, size: .uhd) }
    }

    private static func scaled(_ image: CGImage, _ width: Int, _ height: Int) -> CGImage {
        let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return c.makeImage()!
    }

    /// The steepest steps between neighbours, on average over the hundred steepest of many rows.
    private static func sharpness(_ image: CGImage) -> Double {
        let flat = scaled(image, image.width, image.height), data = flat.dataProvider!.data! as Data
        var steps: [Int] = []
        for y in stride(from: 0, to: flat.height, by: 7) {
            for x in 1..<flat.width { steps.append(abs(Int(data[y * flat.bytesPerRow + x * 4]) - Int(data[y * flat.bytesPerRow + (x - 1) * 4]))) }
        }
        return Double(steps.sorted(by: >).prefix(1000).reduce(0, +)) / 1000
    }
}
