import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayMedia
import EditDayVision
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct FaceFramingTests {
    static func project(turned: Bool = false, _ change: (inout Project) -> Void = { _ in }) async throws -> SessionFixture {
        let f = try SessionFixture()
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mov"), seconds: 6, turned: turned)
        try f.store.mutate(command: "test") { p in
            p.sources = [Source(id: "a", mediaId: "sha256:wide", path: "media/a.mov", role: .talent, duration: 6)]
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 5.5)]
            change(&p)
            return "setup"
        }
        return f
    }

    private func follow(_ f: SessionFixture, _ ids: [String] = []) async throws -> AgentEditResult {
        try await FaceCache.$finder.withValue(WideFilm.finder) { try await AgentEdits(projectDir: f.dir).reframe(ids, true) }
    }

    private func content(_ f: SessionFixture) throws -> SessionContent { try SessionContent.load(project: try f.store.load(), projectDir: f.dir) }

    private func bytes(_ image: CGImage) throws -> Data { try #require(image.dataProvider?.data) as Data }

    private func still(_ f: SessionFixture, _ time: Double, _ change: @escaping @Sendable (inout Project) -> Void) async throws -> Data {
        try f.store.mutate(command: "test") { p in change(&p); return "x" }
        return try bytes(try await StillFrame.image(content: try content(f), atOutput: time))
    }

    private func export(_ f: SessionFixture) async throws -> URL {
        let out = f.dir.appendingPathComponent("o.mp4")
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) {
            try await RenderProject(paths: f.sb.paths).run(preview: true, out: out, projectDir: f.dir, captions: false)
        }
        return out
    }

    @Test(arguments: [false, true]) func theFaceStaysInTheFrameOfTheFinishedVideo(turned: Bool) async throws {
        let f = try await Self.project(turned: turned)
        let made = try await follow(f)
        #expect(made.lines.first?.contains("which moves 1 time") == true, "\(made.lines)")
        let at = try await ShakyFilm.find(.white, in: try await export(f)), scale = 960 / WideFilm.size.height
        try #require(at.count == 150)
        for (n, spot) in at.enumerated() {
            // Whole, in the middle part of the frame, and as high as it was filmed.
            #expect(abs(spot.x / 540 - 0.5) < 0.24, "frame \(n): \(spot.x)")
            #expect(abs(spot.y - WideFilm.place(0.5 + Double(n) / 30).y * scale) < 2.5)
        }
        // While the speaker sits the framing is still: only the sway itself is seen.
        for n in 1..<20 {
            let sway = (WideFilm.place(0.5 + Double(n) / 30).x - WideFilm.place(0.5).x) * scale
            #expect(abs(at[n].x - at[0].x - sway) < 1.5)
        }
        // Not so without it.
        try f.store.mutate(command: "test") { $0.cuts[0].crop = nil; return "off" }
        #expect(try await ShakyFilm.find(.white, in: try await export(f))[10].count < at[10].count / 2)
    }

    @Test func aProjectThatSaysAutoFaceLooksAsItAlwaysDid() async throws {
        let f = try await Self.project()
        let plain = try await still(f, 1) { _ in }
        let old = try await still(f, 1) { $0.cuts[0].crop = Crop(mode: Crop.autoFace) }
        let unasked = try content(f).inputs
        #expect(!FaceCache.isMissing(unasked) && FaceCache.files(unasked).isEmpty)
        // Not even when the faces happen to be known.
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) { try await FaceCache.measure(f.dir.appendingPathComponent("media/a.mov"), projectDir: f.dir) }
        let measured = try await still(f, 1) { _ in }
        #expect(old == plain && measured == plain)
        // Following is what changes it, and off is exactly the old picture.
        _ = try await follow(f)
        #expect(try await still(f, 1) { _ in } != plain)
        _ = try await AgentEdits(projectDir: f.dir).reframe([], false)
        #expect(try await still(f, 1) { _ in } == plain)
    }

    @Test func aSplitAProxyAndTheExportAreFramedAlike() async throws {
        let f = try await Self.project()
        _ = try await follow(f)
        // In the middle of a glide.
        let whole = try await still(f, 2.2) { _ in }
        let split = try await still(f, 2.2) { p in
            var right = p.cuts[0]
            right.id = "c2"; right.in = 2.5; p.cuts[0].out = 2.5
            p.cuts.append(right)
        }
        #expect(split == whole)
        var content = try content(f)
        content.inputs.detailed.timeline.captions = []
        let source = try #require(content.inputs.project.sources.first), proxies = PreviewProxies(projectDir: f.dir)
        _ = try await proxies.generate(source, original: try #require(content.inputs.sources["a"]))
        var small = content
        small.inputs.sources = proxies.sources(for: content.inputs)
        #expect(small.inputs.sources["a"]?.lastPathComponent != "a.mov")
        let exported = try await ShakyFilm.find(.white, in: try await export(f))
        for time in [0.5, 2.2, 4] {
            let sharp = try #require(WideFilm.faces(in: try await StillFrame.image(content: content, atOutput: time)).first)
            let proxy = try #require(WideFilm.faces(in: try await StillFrame.image(content: small, atOutput: time)).first)
            let file = exported[Int((time * 30).rounded())]
            #expect(abs(sharp.midX - proxy.midX) * 540 < 2 && abs(sharp.midY - proxy.midY) * 960 < 2)
            #expect(abs(sharp.midX * 540 - file.x) < 2 && abs(sharp.midY * 960 - file.y) < 2, "\(sharp) \(file)")
        }
    }

    @Test func theCutoutAndItsMatteAreFramedTogether() async throws {
        let f = try await Self.project { p in
            p.compositionSections = [CompositionSection(startMs: 0, endMs: 5000, mode: .cutout, colorHex: "#000000")]
        }
        _ = try await follow(f)
        let source = try #require(try f.store.load().sources.first), matte = f.dir.appendingPathComponent(try #require(MatteCache.path(for: source)))
        try FileManager.default.createDirectory(at: matte.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await WideFilm.write(to: matte, seconds: 6, matte: true)
        let at = try await ShakyFilm.find(.white, in: try await export(f)), most = at.map(\.count).max() ?? 0
        #expect(most > 4000 && at.dropLast(4).allSatisfy { Double($0.count) > Double(most) * 0.95 && abs($0.x / 540 - 0.5) < 0.24 }, "\(at.map(\.count).min() ?? 0) of \(most)")
    }

    @Test(arguments: [false, true]) func marksStayOnTheirThing(turned: Bool) async throws {
        let f = try await Self.project { p in
            // A frame around the face, made to follow it.
            let s = WideFilm.place(0), w = WideFilm.size.width, h = WideFilm.size.height, half = 32.0
            let rect = NormalizedRect(x: (s.x - half) / w, y: (s.y - half) / h, width: 2 * half / w, height: 2 * half / h)
            var mark = PictureHighlight(id: "h1", shape: .box, rect: rect, start: 0, draw: 0, color: "#0000FF", width: 0.012)
            mark.path = MarkPath(seeds: [MarkSeed(time: 0, rect: rect)], keys: (0..<180).map { n in
                let at = WideFilm.place(Double(n) / 30)
                return .init(time: Double(n) / 30, map: AffineMap(tx: (at.x - s.x) / w, ty: (at.y - s.y) / h))
            })
            p.cuts[0].highlights = [mark]
            guard turned else { return }
            p.cuts[0].orientation = ClipOrientation(rotation: 8, flipX: true)
            p.cuts[0].transform = OverlayTransform(y: 0.05, scale: 0.9)
        }
        _ = try await follow(f)
        let out = try await export(f), white = try await ShakyFilm.find(.white, in: out), blue = try await ShakyFilm.find(.blue, in: out)
        #expect(zip(white, blue).allSatisfy { $1.count > 300 && hypot($0.x - $1.x, $0.y - $1.y) < 2 },
                "\(zip(white, blue).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0)")
    }

    @Test func aTransitionShowsBothClipsAsTheyAreFramed() async throws {
        let f = try await Self.project { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 1.5), Cut(id: "c2", source: "a", in: 4, out: 5)]
            p.cuts[1].transition = ClipTransition(.dissolve, seconds: 0.6)
        }
        _ = try await follow(f)
        // Both faces come to the middle, so the dissolve is one square, not two.
        for spot in try await ShakyFilm.find(.white, in: try await export(f)) { #expect(abs(spot.x / 540 - 0.5) < 0.05, "\(spot)") }
    }

    @Test func steadiedFasterAndReversedItStillFollows() async throws {
        let f = try await Self.project { p in
            p.cuts[0].speed = 2
            p.cuts[0].stabilize = Stabilization(strength: 0.5)
        }
        _ = try await follow(f)
        let forward = try await ShakyFilm.find(.white, in: try await export(f))
        try #require(forward.count == 75)
        #expect(forward.allSatisfy { $0.count > 3000 && abs($0.x / 540 - 0.5) < 0.24 }, "\(forward.map(\.x))")
        // The reversed file is another file, so its faces are found anew.
        let session = try await ProjectSession.open(f.dir, watch: false)
        _ = try await session.reverseClips([.picture("c1")])
        let cut = try f.store.load().cuts[0], inputs = try content(f).inputs
        #expect(cut.source != "a" && cut.crop?.followsFace == true && FaceCache.isMissing(inputs))
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) { try await FaceCache.ensure(inputs) }
        let backward = try await ShakyFilm.find(.white, in: try await export(f))
        #expect(backward.count == 75 && backward.allSatisfy { $0.count > 3000 && abs($0.x / 540 - 0.5) < 0.24 }, "\(backward.map(\.x))")
    }

    @Test(.enabled(if: hasFFmpeg)) func hdrFootageIsFramedWithTheSameColours() async throws {
        let f = try SessionFixture(), media = f.dir.appendingPathComponent("media/a.mov"), p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        p.arguments = ["-y", "-v", "error", "-f", "lavfi", "-i", "gradients=s=1920x1080:r=30:d=2:seed=3:c0=0x204080:c1=0xE0A060:x0=0:y0=0:x1=1920:y1=1080:speed=0.00001",
                       "-pix_fmt", "yuv420p10le", "-c:v", "libx265", "-tag:v", "hvc1", "-crf", "10",
                       "-x265-params", "log-level=0:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc",
                       "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc", media.path]
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        try f.store.mutate(command: "test") { p in
            p.sources = [Source(id: "a", mediaId: "sha256:x", path: "media/a.mov", role: .talent, duration: 2)]
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 1.5)]
            p.cuts[0].crop = Crop(mode: Crop.autoFace, follow: true)
            p.cuts[0].punchIn = PunchIn(x: 0.2, y: 0.3)
            return "setup"
        }
        // A face at the left edge.
        let left = FaceFinder { _ in [NormalizedRect(x: 0.15, y: 0.25, width: 0.1, height: 0.15)] }
        let content = try content(f)
        _ = try await FaceCache.$finder.withValue(left) { try await FaceCache.ensure(content.inputs) }
        let still = try await StillFrame.image(content: content, atOutput: 1)
        let file = AVAssetImageGenerator(asset: AVURLAsset(url: try await export(f)))
        #expect(HDRFootageTests.difference(still, try await file.image(at: CMTime(value: 1, timescale: 1)).image) < 2.5)
        let proxies = PreviewProxies(projectDir: f.dir)
        _ = try await proxies.generate(try #require(content.inputs.project.sources.first), original: media)
        var small = content
        small.inputs.sources = proxies.sources(for: content.inputs)
        #expect(HDRFootageTests.difference(still, try await StillFrame.image(content: small, atOutput: 1)) < 2.5)
    }

    @Test func refusedMissingAndCancelledChangeNothing() async throws {
        let f = try await Self.project()
        let before = try f.store.load(), edits = AgentEdits(projectDir: f.dir)
        await #expect(throws: PipelineError.self) { try await edits.reframe(["V1:c9"], true) }
        await #expect(throws: PipelineError.self) { try await edits.reframe([], false) }
        await #expect(throws: PipelineError.self) { try await FaceCache.$finder.withValue(FaceFinder { _ in [] }) { try await edits.reframe([], true) } }
        #expect(try f.store.load() == before)
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(FaceCache.folder))
        // Cancelled while it looks: it stops at once and keeps nothing.
        let looks = Mutex(0), report = Mutex(0.0)
        let slow = FaceFinder { image in
            looks.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(100))
            return WideFilm.faces(in: image)
        }
        let task = Task { try await FaceCache.$finder.withValue(slow) { try await edits.reframe([], true) { done in report.withLock { $0 = max($0, done) } } } }
        while report.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: PipelineError.self) { _ = try await task.value }
        try await Task.sleep(for: .milliseconds(300))
        let seen = looks.withLock { $0 }
        #expect(seen < 25, "\(seen) of 30")
        #expect(try f.store.load() == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.appendingPathComponent(FaceCache.folder).path).isEmpty)
    }

    @Test func oneUndoStepAndWhatIsSaid() async throws {
        let f = try await Self.project { p in
            p.sources.append(Source(id: "up", mediaId: "sha256:up", path: "media/up.mov", role: .talent, duration: 4, display: PixelSize(width: 1080, height: 1920)))
            p.cuts.append(Cut(id: "c2", source: "up", in: 0, out: 1))
        }
        try await ShakyFilm.write(to: f.dir.appendingPathComponent("media/up.mov"), seconds: 1, frame: CMTime(value: 1, timescale: 30))
        let before = try f.store.load(), made = try await follow(f)
        #expect(made.lines.count == 2 && made.lines[1].hasPrefix("has the shape of the video already: V1:c2"), "\(made.lines)")
        let now = try f.store.load()
        #expect(now.version == before.version + 1 && now.cuts[0].crop?.followsFace == true && now.cuts[1].crop == nil)
        let report = try await TimelineReport.load(projectDir: f.dir)
        #expect(report.items.first { $0.id == "V1:c1" }?.settings["framing"] == .string("face") && report.items.first { $0.id == "V1:c2" }?.settings["framing"] == nil)
        let shown = try content(f)
        #expect(FaceFraming.of("c1", in: shown) == .follows(moves: 1) && FaceFraming.of("c2", in: shown) == .fills)
        await #expect(throws: PipelineError.self) { _ = try await follow(f) }
        _ = try await AgentEdits(projectDir: f.dir).undo()
        #expect(try f.store.load().cuts == before.cuts)
        // Thrown away measurements are made again by an export, and until then the middle shows.
        _ = try await follow(f)
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(FaceCache.folder))
        let again = try content(f), inputs = again.inputs
        #expect(FaceCache.isMissing(inputs) && FaceCache.existing(inputs).isEmpty && FaceFraming.of("c1", in: again) == .notMeasured)
        #expect(try await FaceCache.$finder.withValue(WideFilm.finder) { try await FaceCache.ensure(inputs) } == [])
        #expect(!FaceCache.isMissing(inputs) && FaceCache.existing(inputs)["c1"] != nil)
    }

    // MARK: - Punch-ins

    private func punch(_ f: SessionFixture, _ change: PunchInChange, _ ids: [String] = []) async throws -> AgentEditResult {
        try await FaceCache.$finder.withValue(WideFilm.finder) { try await AgentEdits(projectDir: f.dir).punchIn(ids, change) }
    }

    /// The film is 540 pixels high, so the video is made small enough for it to go closer.
    private static func takes(_ change: (inout Project) -> Void = { _ in }) async throws -> SessionFixture {
        try await project { p in
            (p.format.width, p.format.height) = (540, 960)
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 0.8), Cut(id: "c2", source: "a", in: 1, out: 1.8), Cut(id: "c3", source: "a", in: 4, out: 5)]
            change(&p)
        }
    }

    @Test func punchInsAreCloserAboutTheFace() async throws {
        let f = try await Self.takes()
        _ = try await follow(f)
        let wide = try await ShakyFilm.find(.white, in: try await export(f))
        let made = try await punch(f, .alternate(nil))
        #expect(made.lines.first?.hasPrefix("closer: V1:c2 1.12×") == true && made.lines.count == 1, "\(made.lines)")
        let cut = try #require(try f.store.load().cuts[1].punchIn), place = WideFilm.place(1.4)
        #expect(abs((cut.x ?? 0) - place.x / WideFilm.size.width) < 0.01 && abs((cut.y ?? 0) - place.y / WideFilm.size.height) < 0.01)
        let near = try await ShakyFilm.find(.white, in: try await export(f))
        for n in 0..<78 {
            #expect(hypot(near[n].x - wide[n].x, near[n].y - wide[n].y) < 3, "frame \(n): the face stays")
            let size = Double(near[n].count) / Double(wide[n].count)
            #expect((24..<48).contains(n) ? abs(size - 1.2544) < 0.06 : abs(size - 1) < 0.02, "frame \(n): \(size)")
        }
    }

    @Test func aSplitAndAStillShowAPunchInLikeTheExport() async throws {
        let f = try await Self.takes()
        _ = try await punch(f, .set(1.12), ["V1:c2"])
        let whole = try await still(f, 1.3) { _ in }
        let split = try await still(f, 1.3) { p in
            var right = p.cuts[1].piece(first: false)
            right.id = "c9"; right.in = 1.4; p.cuts[1].out = 1.4
            p.cuts.insert(right, at: 2)
        }
        #expect(split == whole)
        // The face is left of the middle, so the closer frame lies against no edge, and the exported file agrees.
        var content = try content(f)
        content.inputs.detailed.timeline.captions = []
        let drawn = try await StillFrame.image(content: content, atOutput: 1.3)
        let exporter = AVAssetImageGenerator(asset: AVURLAsset(url: try await export(f)))
        exporter.requestedTimeToleranceBefore = .zero; exporter.requestedTimeToleranceAfter = .zero
        let file = try await exporter.image(at: CMTime(value: 39, timescale: 30)).image
        #expect(HDRFootageTests.difference(drawn, file) < 3)
    }

    @Test func thePlayerShowsWhatTheStillShows() async throws {
        let f = try await Self.takes { $0.cuts[0].out = 1.0 }
        _ = try await follow(f)
        _ = try await punch(f, .set(1.12), ["V1:c2"])
        let session = try await ProjectSession.open(f.dir, watch: false), content = await session.content
        var middle = content
        for i in middle.inputs.detailed.timeline.segments.indices {
            middle.inputs.detailed.timeline.segments[i].followsFace = nil
            middle.inputs.detailed.timeline.segments[i].punchIn = nil
        }
        for (time, image) in try await TransitionTests.played(session, at: [0.4, 1.4, 2.4]) {
            #expect(HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image) < 1, "player at \(time)")
            #expect(HDRFootageTests.difference(try await StillFrame.image(content: middle, atOutput: time), image) > 3, "framed at \(time)")
        }
    }

    @Test func aFinalExportLooksForTheFacesItself() async throws {
        let f = try await Self.project { p in
            (p.format.width, p.format.height) = (540, 960)
            p.cuts = [Cut(id: "c1", source: "a", in: 4, out: 5)]
            p.cuts[0].crop = Crop(mode: Crop.autoFace, follow: true)
        }
        #expect(FaceCache.isMissing(try content(f).inputs))
        let out = f.dir.appendingPathComponent("final.mp4")
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) {
            try await RenderProject(paths: f.sb.paths).run(preview: false, out: out, projectDir: f.dir, captions: false)
        }
        let measured = try content(f).inputs
        #expect(!FaceCache.isMissing(measured))
        #expect(try await ShakyFilm.find(.white, in: out).allSatisfy { $0.count > 3000 && abs($0.x / 540 - 0.5) < 0.05 })
    }

    @Test func atTheEdgeOfThePictureNothingShowsThrough() async throws {
        // Followed to both edges and closer: no dark or see-through line at the sides.
        let f = try await Self.takes { p in
            for i in p.cuts.indices { p.cuts[i].crop = Crop(mode: Crop.autoFace, follow: true) }
            p.cuts[0].punchIn = PunchIn(scale: 1.1, x: 0, y: 0)
        }
        let edges = FaceFinder { _ in [NormalizedRect(x: 0, y: 0.2, width: 0.05, height: 0.1)] }
        let inputs = try content(f).inputs
        try await FaceCache.$finder.withValue(edges) { _ = try await FaceCache.ensure(inputs) }
        for time in [0.4, 1.2] {
            var content = try content(f)
            content.inputs.detailed.timeline.captions = []
            let image = try await StillFrame.image(content: content, atOutput: time), data = try bytes(image)
            // The upper part of the film is an even grey.
            for x in [0, 1, 538, 539] {
                let at = 40 * image.bytesPerRow + x * image.bitsPerPixel / 8
                #expect(data[at + 1] > 70 && data[at + 1] < 110, "\(time) s, column \(x): \(data[at + 1])")
            }
        }
    }

    @Test func punchInsAreOneUndoStepAndSayWhatTheyLeftAlone() async throws {
        let f = try await Self.takes { p in
            p.cuts[1].zoomKeyframes = [ZoomKeyframe(sourceTime: 1, scale: 1.3)]
            p.cuts.append(Cut(id: "c4", source: "a", in: 5.2, out: 5.6))
        }
        let before = try f.store.load(), edits = AgentEdits(projectDir: f.dir)
        #expect(try await edits.punchIns().bareJumpCuts.map(\.clip) == ["V1:c4"])
        let made = try await punch(f, .alternate(1.4))
        // 540 pixels for 960: 1.78 times already, so 1.12 is the most.
        #expect(made.lines.first == "closer: V1:c3 1.12×" && made.lines[1] == "V1:c3: less, to stay sharp" && made.lines[2].hasPrefix("V1:c2: left alone, own zoom"), "\(made.lines)")
        let now = try f.store.load()
        #expect(now.version == before.version + 1 && now.cuts[1] == before.cuts[1] && now.cuts[2].punchIn?.scale == 1.12)
        #expect(try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == "V1:c3" }?.settings["punchIn"] == .string("1.12"))
        #expect(try await edits.punchIns().closer.map(\.clip) == ["V1:c3"])
        await #expect(throws: PipelineError.self, "own zoom") { _ = try await punch(f, .set(nil), ["V1:c2"]) }
        // Asked for more than the recording allows, twice: the reason is said, not "like that already".
        for more in [PunchInChange.alternate(1.4), .set(1.3)] {
            let error = await #expect(throws: PipelineError.self) { _ = try await punch(f, more, more == .set(1.3) ? ["V1:c3"] : []) }
            #expect(error?.message == "The recording cannot be shown closer than 1.12× and stay sharp.")
        }
        let same = await #expect(throws: PipelineError.self) { _ = try await punch(f, .set(1.12), ["V1:c3"]) }
        #expect(same?.message == "The clips are like that already.")
        await #expect(throws: PipelineError.self) { _ = try await punch(f, .set(3)) }
        await #expect(throws: PipelineError.self) { _ = try await punch(f, .off, ["V1:c9"]) }
        #expect(try f.store.load() == now)
        _ = try await punch(f, .off)
        #expect(try f.store.load().cuts == before.cuts)
        await #expect(throws: PipelineError.self, "none") { _ = try await punch(f, .off) }
        _ = try await edits.undo()
        #expect(try f.store.load().cuts == now.cuts)
        // A video too big for the recording.
        try f.store.mutate(command: "test") { p in (p.format.width, p.format.height) = (1080, 1920); p.cuts = before.cuts; return "big" }
        await #expect(throws: PipelineError.self) { _ = try await punch(f, .alternate(nil)) }
    }

    @Test func aClipWithAPunchInIsNotMovedToAnotherTrackWithoutSaying() throws {
        var p = Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "a.mov", duration: 9)])
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 3, out: 5)]
        p.cuts[1].punchIn = PunchIn()
        let timeline = TimelineBuilder.build(project: p, words: nil, captions: nil, style: .default)
        #expect(throws: (any Error).self) { try PrecisionPicture.toVideo("c2", frame: 0, lane: -1, project: &p, timeline: timeline) }
        p.cuts[1].punchIn = nil
        try PrecisionPicture.toVideo("c2", frame: 0, lane: -1, project: &p, timeline: timeline)
    }

    // MARK: - Real footage

    private static let recording = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("refs/sim/raw.mp4")

    /// Real footage of the project's owner, never in the repository.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: recording.path))) func realFootageHasAFace() async throws {
        let image = try await SourceStill.image(Self.recording, time: 5, maxSize: 800), faces = await FaceFinder.faces(in: image)
        let face = try #require(faces.max { $0.height < $1.height })
        #expect(face.height > 0.05 && face.midY < 0.6 && face.midX > 0.2 && face.midX < 0.8)
    }
}
