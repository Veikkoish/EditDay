import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayMedia
import EditDayVision
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// A textured scene with one white square on a black ground in it, filmed by an unsteady hand. Where the square is in the drawn video says how
/// much shaking is left, however the correction was made.
enum ShakyFilm {
    static let size = CGSize(width: 540, height: 960)
    static let square = CGRect(x: 230, y: 420, width: 80, height: 80)

    /// Where the scene is at `t`, in pixels.
    static func hand(_ t: Double) -> (x: Double, y: Double) {
        (6 * sin(t * 21) + 3 * sin(t * 47 + 1) + 8 * sin(t * 5), 6 * sin(t * 25 + 2) + 2 * sin(t * 39))
    }

    /// `matte`: only the square, white on black, as a person matte would be.
    static func write(to url: URL, seconds: Double, frame: CMTime, matte: Bool = false) async throws {
        try? FileManager.default.removeItem(at: url)
        let w = Int(size.width), h = Int(size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var seed: UInt64 = 11
        func next(_ low: Double, _ high: Double) -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return low + Double(seed >> 40) / Double(1 << 24) * (high - low)
        }
        let boxes = (0..<700).map { _ in (CGRect(x: next(-80, 600), y: next(-80, 1020), width: next(8, 50), height: next(8, 50)), next(0.1, 0.6)) }
        for n in 0..<Int(seconds / frame.seconds) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            let time = CMTimeMultiply(frame, multiplier: Int32(n)), at = hand(time.seconds)
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            let c = try #require(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                           bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            c.setFillColor(gray: matte ? 0 : 0.5, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: at.x, ty: Double(h) - at.y))
            if !matte { for (rect, gray) in boxes { c.setFillColor(gray: gray, alpha: 1); c.fill(rect) } }
            c.setFillColor(gray: 0, alpha: 1)
            c.fill(square.insetBy(dx: -40, dy: -40))
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(square)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: time)
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    enum Ink { case white, blue }

    /// Middle and number of the pixels in `ink`, per frame of a finished video. White by brightness, which unlike colour is
    /// stored for every pixel: a tenth of a pixel counts here.
    static func find(_ ink: Ink, in url: URL) async throws -> [(x: Double, y: Double, count: Int)] {
        try await withTaskExecutorPreference(ReaderThreads.shared) { try await read(ink, in: url) }
    }

    private static func read(_ ink: Ink, in url: URL) async throws -> [(x: Double, y: Double, count: Int)] {
        let asset = AVURLAsset(url: url), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        try #require(reader.startReading())
        var out: [(x: Double, y: Double, count: Int)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let row = CVPixelBufferGetBytesPerRow(buffer)
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
            func middle(_ xs: Range<Int>, _ ys: Range<Int>, _ weight: (Int, Int, Int) -> Int) -> (x: Double, y: Double, count: Int) {
                var sx = 0, sy = 0, total = 0, n = 0
                for y in ys {
                    for x in xs {
                        let p = base + y * row + x * 4, much = weight(Int(p[2]), Int(p[1]), Int(p[0]))
                        if much > 0 { sx += x * much; sy += y * much; total += much }
                        if much > 100 { n += 1 }
                    }
                }
                return (Double(sx) / Double(max(1, total)), Double(sy) / Double(max(1, total)), n)
            }
            if ink == .blue { out.append(middle(0..<w, 0..<h) { r, g, b in max(0, b - max(r, g) - 30) }); continue }
            // Roughly, then every shade of its edges inside the black ground.
            let near = middle(0..<w, 0..<h) { r, _, _ in r > 200 ? 200 : 0 }, x = Int(near.x), y = Int(near.y)
            out.append(middle(max(0, x - 62)..<min(w, x + 63), max(0, y - 62)..<min(h, y + 63)) { r, _, _ in r > 12 ? r : 0 })
        }
        return out
    }

    /// Mean jump against an even movement, pixels.
    static func jitter(_ at: [(x: Double, y: Double, count: Int)]) -> Double {
        var sum = 0.0
        for n in 1..<at.count - 1 {
            let x = at[n - 1].x - 2 * at[n].x + at[n + 1].x, y = at[n - 1].y - 2 * at[n].y + at[n + 1].y
            sum += hypot(x, y)
        }
        return sum / Double(max(1, at.count - 2))
    }
}

@Suite(.heavyMedia) struct StabilizationTests {
    private func project(frame: CMTime = CMTime(value: 1, timescale: 30), _ change: (inout Project) -> Void) async throws -> SessionFixture {
        let f = try SessionFixture()
        try await ShakyFilm.write(to: f.dir.appendingPathComponent("media/a.mov"), seconds: 4, frame: frame)
        try f.store.mutate(command: "test") { p in
            p.sources = [Source(id: "a", mediaId: "sha256:shaky", path: "media/a.mov", role: .talent, duration: 4)]
            p.cuts = [Cut(id: "c1", source: "a", in: 16.0 / 30, out: 3)]
            change(&p)
            return "setup"
        }
        return f
    }

    private func export(_ f: SessionFixture, _ name: String = "o") async throws -> URL {
        _ = try await StabilizationCache.ensure(try RenderInputs.load(projectDir: f.dir))
        let out = f.dir.appendingPathComponent(name + ".mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: out, projectDir: f.dir, captions: false)
        return out
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let testDescription: String, frame: CMTime, speed: Double?
    }

    @Test(arguments: [
        Case(testDescription: "30 fps", frame: CMTime(value: 1, timescale: 30), speed: nil),
        Case(testDescription: "29.97 fps in a 30 fps video", frame: CMTime(value: 1001, timescale: 30_000), speed: nil),
        Case(testDescription: "60 fps footage", frame: CMTime(value: 1, timescale: 60), speed: nil),
        Case(testDescription: "1.5 times as fast", frame: CMTime(value: 1, timescale: 30), speed: 1.5),
    ])
    func theShakingIsGoneFromTheDrawnVideo(_ c: Case) async throws {
        let f = try await project(frame: c.frame) { p in p.cuts[0].speed = c.speed }
        let before = try await ShakyFilm.find(.white, in: try await export(f, "before"))
        try f.store.mutate(command: "test") { p in p.cuts[0].stabilize = Stabilization(); return "on" }
        let after = try await ShakyFilm.find(.white, in: try await export(f))
        let (shaky, steady) = (ShakyFilm.jitter(before), ShakyFilm.jitter(after))
        #expect(shaky > 2 && steady < shaky * 0.06, "\(shaky) → \(steady)")
        // Nothing but a little enlarging happened to the picture itself.
        #expect(after.allSatisfy { Double($0.count) > Double(before[0].count) * 0.98 && Double($0.count) < Double(before[0].count) * 1.25 })
    }

    @Test func overlaysAreSteadiedToTheirLoopsEndAndMarksStayOnTheirThing() async throws {
        let f = try await project { p in
            p.cuts[0].out = 3.8
            var c = Cutaway(id: "k", start: .t(0), end: .t(3), kind: .video, asset: "media/b.mov", params: .object(["in": .number(0.3)]))
            c.lane = -1; c.manualRange = 0...3; c.mediaOffset = 0.5
            c.stabilize = Stabilization()
            p.cutaways = [c]
        }
        let film = f.dir.appendingPathComponent("media/b.mov")
        // 1.7 s from `in` to the end, so it starts over at 1.2 s.
        try await ShakyFilm.write(to: film, seconds: 2, frame: CMTime(value: 1, timescale: 30))
        let steady = try await ShakyFilm.find(.white, in: try await export(f))
        #expect(ShakyFilm.jitter(Array(steady[2..<34])) < 0.4 && ShakyFilm.jitter(Array(steady[40..<84])) < 0.4)

        // A ring that was made to follow the square in the raw film.
        try f.store.mutate(command: "test") { p in
            p.cutaways = []
            let s = ShakyFilm.square.insetBy(dx: -14, dy: -14), w = ShakyFilm.size.width, h = ShakyFilm.size.height
            let rect = NormalizedRect(x: s.minX / w, y: s.minY / h, width: s.width / w, height: s.height / h)
            var mark = PictureHighlight(id: "h1", shape: .box, rect: rect, start: 0, draw: 0, color: "#0000FF", width: 0.012)
            mark.path = MarkPath(seeds: [MarkSeed(time: 0, rect: rect)], keys: (0..<120).map { n in
                let t = Double(n) / 30, at = ShakyFilm.hand(t)
                return .init(time: t, map: AffineMap(tx: at.x / w, ty: at.y / h))
            })
            p.cuts[0].highlights = [mark]
            p.cuts[0].stabilize = Stabilization()
            return "mark"
        }
        let out = try await export(f), white = try await ShakyFilm.find(.white, in: out), blue = try await ShakyFilm.find(.blue, in: out)
        #expect(ShakyFilm.jitter(white) < 0.4 && white.count == blue.count)
        #expect(zip(white, blue).allSatisfy { $1.count > 500 && hypot($0.x - $1.x, $0.y - $1.y) < 1.2 },
                "\(zip(white, blue).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0)")
    }

    @Test func theCutoutMovesWithThePicture() async throws {
        let f = try await project { p in
            p.cuts[0].stabilize = Stabilization(strength: 1)
            p.compositionSections = [CompositionSection(startMs: 0, endMs: 2400, mode: .cutout, colorHex: "#000000")]
        }
        let source = try #require(try f.store.load().sources.first), path = try #require(MatteCache.path(for: source))
        let matte = f.dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: matte.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await ShakyFilm.write(to: matte, seconds: 4, frame: CMTime(value: 1, timescale: 30), matte: true)
        let white = try await ShakyFilm.find(.white, in: try await export(f))
        // An unsteadied matte would cut a part of the square off.
        let most = white.map(\.count).max() ?? 0
        #expect(ShakyFilm.jitter(white) < 0.4 && white.dropLast(8).allSatisfy { Double($0.count) > Double(most) * 0.97 })
    }

    @Test func aSplitChangesNothingAndOffIsTheOriginal() async throws {
        let f = try await project { _ in }
        func still(_ change: @escaping @Sendable (inout Project) -> Void) async throws -> Data {
            try f.store.mutate(command: "test") { p in change(&p); return "x" }
            let content = try SessionContent.load(project: try f.store.load(), projectDir: f.dir)
            _ = try await StabilizationCache.ensure(content.inputs)
            let image = try await StillFrame.image(content: content, atOutput: 1.5)
            return try #require(image.dataProvider?.data) as Data
        }
        let plain = try await still { _ in }
        let steady = try await still { $0.cuts[0].stabilize = Stabilization() }
        let split = try await still { p in
            var right = p.cuts[0]
            right.id = "c2"; right.in = 1.5; p.cuts[0].out = 1.5
            p.cuts.append(right)
        }
        #expect(steady != plain && split == steady)
        #expect(try await still { p in for i in p.cuts.indices { p.cuts[i].stabilize = nil } } == plain)
    }

    @Test func aPreviewProxyIsFramedLikeTheOriginal() async throws {
        let f = try await project { $0.cuts[0].stabilize = Stabilization(strength: 1) }
        var content = try SessionContent.load(project: try f.store.load(), projectDir: f.dir)
        _ = try await StabilizationCache.ensure(content.inputs)
        content.inputs.detailed.timeline.captions = []
        let source = try #require(content.inputs.project.sources.first), proxies = PreviewProxies(projectDir: f.dir)
        _ = try await proxies.generate(source, original: try #require(content.inputs.sources["a"]))
        var small = content
        small.inputs.sources = proxies.sources(for: content.inputs)
        #expect(small.inputs.sources["a"]?.lastPathComponent != "a.mov")
        func apart() async throws -> Double {
            HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: 1.2), try await StillFrame.image(content: small, atOutput: 1.2))
        }
        // The proxy is coarser, but no more so than without steadying.
        let steadied = try await apart()
        content.inputs.detailed.timeline.segments[0].stabilize = nil; small.inputs.detailed.timeline.segments[0].stabilize = nil
        let plain = try await apart()
        #expect(steadied < plain * 1.1 + 0.5, "\(steadied) \(plain)")
    }

    @Test func severalClipsAreOneUndoStepAndWhatCannotBeIsRefused() async throws {
        let f = try await project { p in
            var video = Cutaway(id: "v", start: .t(0.5), end: .t(1.5), kind: .video, asset: "media/a.mov", params: .object(["in": .number(1)]))
            video.lane = -1; video.manualRange = 0.5...1.5
            p.cutaways = [video, Cutaway(id: "p", start: .t(1.6), end: .t(2), kind: .photo, asset: "media/p.png")]
            p.cutaways[1].manualRange = 1.6...2
        }
        let edits = AgentEdits(projectDir: f.dir), before = try f.store.load()
        let made = try await edits.stabilize(["V1:c1", "v"], [.strength(0.8), .hold(1)])
        var now = try f.store.load()
        #expect(now.version == before.version + 1 && made.lines.count == 2 && made.lines[0].contains("crops"), "\(made.lines)")
        // Timeline second 1 in each file.
        #expect(abs((now.cuts[0].stabilize?.hold ?? 0) - (16.0 / 30 + 1)) < 1e-9 && now.cutaways[0].stabilize?.hold == 1.5)
        #expect(try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == "v" }?.settings["stabilize"] == .string("0.8, held still"))
        _ = try await edits.stabilize(["v"], [.smooth])
        now = try f.store.load()
        #expect(now.cutaways[0].stabilize == Stabilization(strength: 0.8))
        _ = try await edits.stabilize(["v"], [.off])
        #expect(try f.store.load().cutaways[0].stabilize == nil)
        for _ in 0..<3 { _ = try await edits.undo() }
        now = try f.store.load()
        #expect(now.cuts == before.cuts && now.cutaways == before.cutaways)
        for (ids, change) in [(["p"], StabilizationChange.smooth), (["nope"], .smooth), (["v"], .strength(2)), (["v"], .hold(9)), (["v", "v"], .smooth), ([], .off)] {
            await #expect(throws: PipelineError.self, "\(ids)") { try await edits.stabilize(ids, [change]) }
        }
        #expect(try f.store.load() == now)
    }

    @Test func aStrengthIsTriedOutAsItWillBeSaved() async throws {
        let f = try await project { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 1.5), Cut(id: "c2", source: "a", in: 1.5, out: 2.5)]
            p.cuts[0].stabilize = Stabilization(strength: 0.2)
        }
        let content = try SessionContent.load(project: try f.store.load(), projectDir: f.dir)
        _ = try await StabilizationCache.ensure(content.inputs)
        #expect(StabilizationInfo.applies(to: "V1:c1", in: content) && !StabilizationInfo.applies(to: "V1:no", in: content))
        let tried = StabilizationInfo.trying(strength: 0.9, on: ["V1:c1", "V1:c2"], in: content)
        _ = try await AgentEdits(projectDir: f.dir).stabilize(["V1:c1", "V1:c2"], [.strength(0.9)])
        let saved = try SessionContent.load(project: try f.store.load(), projectDir: f.dir)
        #expect(tried.steady == StabilizationCache.existing(saved.inputs) && tried.steady[cut: "c2"] != nil)
        #expect(tried.info == StabilizationInfo.of("V1:c1", in: saved) && tried.info?.cropped != nil && tried.info?.wasSteady == false)
    }

    @Test func holdFollowsItsFrameThroughMovesAndReversing() throws {
        var cut = Cut(id: "c1", source: "a", in: 2, out: 4)
        cut.stabilize = Stabilization(hold: 3)
        #expect(ReverseClip.mirror(cut, source: "r", end: 6).stabilize?.hold == 3)
        #expect(ReverseClip.mirror(cut, source: "r", end: 8).stabilize?.hold == 5)
        #expect(cut.movedToFile(startingLater: 1)?.stabilize?.hold == 2)
        var other = cut
        other.stabilize = nil
        #expect(other.stabilize != cut.stabilize)
    }

    @Test func cancellingStopsReadingTheFile() async throws {
        let f = try await project { _ in }
        let frames = Mutex(0)
        let task = Task { try await MotionAnalyzer().analyze(url: f.dir.appendingPathComponent("media/a.mov")) { _ in frames.withLock { $0 += 1 } } }
        while frames.withLock({ $0 }) < 3 { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        await #expect(throws: VisionError.self) { try await task.value }
        #expect(frames.withLock { $0 } < 60, "of 120")
    }

    @Test func aLoopingOverlayIsHeldAsShownAndANewFileStartsAfresh() async throws {
        let f = try await project { p in
            p.cuts[0].out = 3.9
            var c = Cutaway(id: "k", start: .t(0), end: .t(3), kind: .video, asset: "media/b.mov", params: .object(["in": .number(0.5)]))
            c.lane = -1; c.manualRange = 0...3
            p.cutaways = [c]
        }
        // 1.5 s from `in`, so timeline second 2 shows file second 1.
        try await ShakyFilm.write(to: f.dir.appendingPathComponent("media/b.mov"), seconds: 2, frame: CMTime(value: 1, timescale: 30))
        _ = try await AgentEdits(projectDir: f.dir).stabilize(["k"], [.hold(2)])
        let hold = try #require(try f.store.load().cutaways[0].stabilize?.hold)
        #expect(abs(hold - 1) < 0.02, "\(hold)")
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.swapCutawayAsset(id: "k", file: f.dir.appendingPathComponent("media/a.mov"), expected: await session.state().base)
        #expect(try f.store.load().cutaways[0].stabilize == nil)
    }

    @Test func oneBadFileDoesNotKeepTheOthersFromBeingMeasured() async throws {
        let f = try await project { p in
            p.cuts[0].stabilize = Stabilization()
            var c = Cutaway(id: "k", start: .t(0), end: .t(1), kind: .video, asset: "media/bad.mov")
            c.lane = -1; c.manualRange = 0...1; c.stabilize = Stabilization()
            p.cutaways = [c]
            p.sources.insert(Source(id: "b", mediaId: "sha256:bad", path: "media/bad.mov", role: .talent, duration: 4), at: 0)
            p.cuts.insert(Cut(id: "c0", source: "b", in: 0, out: 1), at: 0)
            p.cuts[0].stabilize = Stabilization()
        }
        try Data("no video".utf8).write(to: f.dir.appendingPathComponent("media/bad.mov"))
        let inputs = try RenderInputs.load(projectDir: f.dir)
        await #expect(throws: PipelineError.self) { try await StabilizationCache.ensure(inputs) }
        #expect(StabilizationCache.existing(inputs)[cut: "c1"] == nil)
        await #expect(throws: PipelineError.self) { try await StabilizationCache.ensure(inputs, pastFailures: true) }
        #expect(StabilizationCache.existing(inputs)[cut: "c1"] != nil)
    }

    @Test func measuringIsKeptSharedAndCanBeCancelled() async throws {
        let f = try await project { $0.cuts[0].stabilize = Stabilization() }
        let inputs = try RenderInputs.load(projectDir: f.dir), file = try #require(inputs.sources["a"])
        #expect(StabilizationCache.isMissing(inputs) && StabilizationCache.existing(inputs).isEmpty)
        let cancelled = Task { try await StabilizationCache.measure(file, projectDir: f.dir) }
        cancelled.cancel()
        await #expect(throws: PipelineError.self) { _ = try await cancelled.value }
        async let one = StabilizationCache.measure(file, projectDir: f.dir)
        async let two = StabilizationCache.measure(file, projectDir: f.dir)
        let (a, b) = try await (one, two)
        #expect(a == b && a.followed == 1 && !StabilizationCache.isMissing(inputs))
        #expect(StabilizationCache.existing(inputs)[cut: "c1"] != nil)
        // The same film elsewhere is known already; another one is not.
        let copy = f.dir.appendingPathComponent("media/copy.mov")
        try FileManager.default.copyItem(at: file, to: copy)
        #expect(StabilizationCache.motion(of: copy, projectDir: f.dir) == a)
        try Data("no video".utf8).write(to: copy)
        await #expect(throws: PipelineError.self) { try await StabilizationCache.measure(copy, projectDir: f.dir) }
    }
}
