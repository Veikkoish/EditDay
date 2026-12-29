import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// Wide recordings shown whole, through the session, `eday` and the whole render.
@Suite(.heavyMedia) struct ClipPictureBackdropTests {
    /// Clips c1 to c3 of a horizontal recording and c4 of one with the shape of the video.
    static func fixture() async throws -> SessionFixture {
        let f = try TransitionTests.fixture()
        try f.store.mutate(command: "test") { p in
            p.sources[0].display = PixelSize(width: 960, height: 540)
            var tall = p.sources[0]
            (tall.id, tall.mediaId, tall.display) = ("b", "b", PixelSize(width: 1080, height: 1920))
            p.sources.append(tall)
            p.cuts.append(Cut(id: "c4", source: "b", in: 0, out: 1))
            return "shapes"
        }
        return f
    }

    @Test func allClipsInOneStep() async throws {
        let f = try await Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir), session = try await ProjectSession.open(f.dir, watch: false), start = await session.snapshot.project.cuts
        func cuts() throws -> [Cut] { try f.store.load().cuts }
        func settings(_ id: String) async throws -> [String: JSONValue] { try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == id }?.settings ?? [:] }
        let made = try await edits.fit([], true, blur: 0.5)
        #expect(try cuts().map { $0.crop?.fits == true && $0.backdrop?.blur == 0.5 } == [true, true, true, false], "the last has the shape of the video")
        #expect(made.lines == ["all of the picture shows: V1:c1, V1:c2, V1:c3, with a blurred copy around it (v\(made.version))", "has the shape of the video already: V1:c4"])
        let (two, four) = (try await settings("V1:c2"), try await settings("V1:c4"))
        #expect(two == ["fit": .bool(true), "blur": .number(0.5)] && four.isEmpty)
        await #expect(throws: PipelineError.self) { try await edits.fit([], true, blur: 0.5) }
        await #expect(throws: PipelineError.self) { try await edits.fit(["V1:c4"], true) }
        await #expect(throws: PipelineError.self) { try await edits.fit(["V1:c9"], true) }
        await #expect(throws: PipelineError.self) { try await edits.fit(["V1:c1"], true, blur: 7) }
        _ = try await edits.fit(["V1:c1"], true, blur: 0)
        #expect(try cuts()[0].backdrop == nil && cuts()[0].crop?.fits == true)
        _ = try await edits.fit([], false, blur: 0)
        #expect(try cuts() == start, "nothing is left in the file")
        _ = try await edits.undo()
        #expect(try cuts()[1].crop?.fits == true)
    }

    @Test func throughSet() async throws {
        let f = try await Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir)
        func set(_ text: String) async throws -> Cut? {
            var fields: [AgentField] = []
            for part in text.split(separator: " ") { fields.append(try AgentField(String(part))) }
            _ = try await edits.set("V1:c1", fields)
            return try f.store.load().cuts.first
        }
        #expect(try await set("scale=0.6 blur=on")?.backdrop == ClipBackdrop())
        #expect(try await set("blur=0.8")?.backdrop?.strength == 0.8)
        #expect(try await set("blur=on fit=on")?.backdrop?.strength == 0.8, "on keeps the strength")
        #expect(try await set("blur=off fit=off scale=1") == Cut(id: "c1", source: "a", in: 0.5, out: 1.5))
        for wrong in ["blur=2", "blur=0.01", "blur=soft", "fit=0.5"] { await #expect(throws: PipelineError.self, "\(wrong)") { try await set(wrong) } }
    }

    @Test(.enabled(if: hasFFmpeg)) func aFittedClipFollowsNoFace() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mp4"), seconds: 6)
        let edits = AgentEdits(projectDir: f.dir)
        func crops() throws -> [String?] { try f.store.load().cuts.map { $0.crop.map { $0.followsFace ? "face" : $0.mode } } }
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) { try await edits.reframe([], true) }
        _ = try await edits.fit(["V1:c2"], true)
        #expect(try crops() == ["face", "fit", "face"])
        _ = try await edits.reframe([], false)
        #expect(try crops() == [nil, "fit", nil], "it was not following")
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) { try await edits.reframe(["V1:c2"], true) }
        #expect(try crops() == [nil, "face", nil])
    }

    /// The still (`eday frame`), the player, the exported file and the small preview copies show the same picture.
    @Test(.enabled(if: hasFFmpeg)) func previewStillAndExportAgree() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        try await WideFilm.write(to: f.dir.appendingPathComponent("media/a.mp4"), seconds: 6)
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setClipPicture(ids: ["c1", "c2", "c3"], ClipPictureChange(fits: true, blur: 0.5), expected: nil)
        try await session.setClipPicture(ids: ["c2"], ClipPictureChange(y: 0.1, scale: 0.6, fits: false), expected: nil)
        try await session.setClipPicture(ids: ["c3"], ClipPictureChange(fadeOut: 0.5, rotation: 8), expected: nil)
        try await session.setTransitions(into: ["c2"], TransitionChange(kind: .slide, seconds: 0.4), expected: EditBase(await session.snapshot))
        let file = f.dir.appendingPathComponent("drawn.mp4"), content = await session.content
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: file, projectDir: f.dir)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        let frames = [10, 28, 45, 70, 83]
        for (n, still) in zip(frames, try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })) {
            let off = HDRFootageTests.difference(still, try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image)
            #expect(off < 3, "frame \(n): \(off)")
        }
        for (time, image) in try await TransitionTests.played(session, at: [0.3, 0.95, 1.5, 2.8]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image)
            #expect(off < 1, "player at \(time): \(off)")
        }
        let proxies = PreviewProxies(projectDir: f.dir)
        for source in content.inputs.project.sources { _ = try await proxies.generate(source, original: try #require(content.inputs.sources[source.id])) }
        var small = content
        small.inputs.sources = proxies.sources(for: content.inputs)
        #expect(small.inputs.sources != content.inputs.sources)
        for (x, y) in zip(try await StillFrame.images(content: small, atOutput: [0.5, 1.5]), try await StillFrame.images(content: content, atOutput: [0.5, 1.5])) {
            #expect(HDRFootageTests.difference(x, y) < 4)
        }
    }
}
