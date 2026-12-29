import EditDayCore
@testable import EditDayGraphics
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// Copies a real decodable clip for each piece, except pieces whose `values.title` is in `failing`.
final class ClipMotionRenderer: MotionRendering {
    let backend = "webkit-1"
    let clip: URL
    let failing = Mutex<[String: MotionError]>([:])
    let rendered = Mutex<[String]>([])

    init(clip: URL) { self.clip = clip }

    func render(_ spec: MotionSpec, to url: URL, progress: (@Sendable (Double) -> Void)?)
        async throws(MotionError) -> MotionRenderReport
    {
        let title = spec.values["title"]?.stringValue ?? ""
        if let failure = failing.withLock({ $0[title] }) { throw failure }
        rendered.withLock { $0.append(title) }
        do {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.copyItem(at: clip, to: url)
        } catch { throw .writer("\(error)") }
        return MotionRenderReport(frames: spec.frameCount, wallSeconds: 0.1, bytes: 1, alphaMode: "none", backend: backend)
    }
}

@Suite(.heavyMedia, .serialized) struct MotionRenderFailureTests {
    let f: SessionFixture
    let templates: URL
    let renderer: ClipMotionRenderer
    let pipeline: MotionPipeline

    init() throws {
        f = try SessionFixture(video: true)
        templates = f.sb.root.appendingPathComponent("templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
        try Data("<html>one</html>".utf8).write(to: templates.appendingPathComponent("demo.html"))
        try Data(#"{"type":"object","required":["title"],"properties":{"title":{"type":"string"}}}"#.utf8)
            .write(to: templates.appendingPathComponent("demo.params.schema.json"))
        let clip = f.sb.root.appendingPathComponent("clip.mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        p.arguments = ["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=30:duration=3",
                       "-pix_fmt", "yuv420p", "-c:v", "libx264", clip.path]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        renderer = ClipMotionRenderer(clip: clip)
        pipeline = MotionPipeline(renderer: renderer, templatesDirectory: templates)
    }

    /// Three pieces, rendered and recorded; then the template page changes so every hash changes.
    func addThreeAndInvalidate() async throws -> [Cutaway] {
        for (title, range) in [("one", (0, 1)), ("two", (2, 3)), ("three", (4, 6))] {
            _ = try await pipeline.add(.init(template: "demo", startWord: range.0, endWord: range.1,
                                             values: #"{"title":"\#(title)"}"#, cues: []),
                                       paths: f.sb.paths, projectDir: f.dir)
        }
        let before = try f.store.load().cutaways
        #expect(before.count == 3 && before.allSatisfy { $0.asset != nil })
        try Data("<html>two</html>".utf8).write(to: templates.appendingPathComponent("demo.html"))
        return before
    }

    @Test(.enabled(if: hasFFmpeg)) func oneFailedPieceIsANoteAndTheOthersAreDrawnAndRecorded() async throws {
        let before = try await addThreeAndInvalidate()
        renderer.failing.withLock { $0["two"] = .page("boom") }
        let summary = try await RenderProject(paths: f.sb.paths, motion: pipeline).run(projectDir: f.dir)
        #expect(summary.cutaways == 2, "\(summary.notes ?? [])")
        #expect(summary.notes?.contains { $0.contains("motion \(before[1].id) failed") && $0.contains("boom") } == true)
        let after = try f.store.load().cutaways
        #expect(after[0].asset != before[0].asset && after[2].asset != before[2].asset)
        #expect(after[1].asset == before[1].asset, "the failed piece keeps its recorded (old) asset")
        // The old file still exists and decodes, yet it is not drawn.
        #expect(FileManager.default.fileExists(atPath: f.dir.appendingPathComponent(before[1].asset ?? "").path))
    }

    @Test(.enabled(if: hasFFmpeg)) func cancellationStillAborts() async throws {
        _ = try await addThreeAndInvalidate()
        renderer.failing.withLock { $0["two"] = .cancelled }
        await #expect(throws: PipelineError.motion(.cancelled)) {
            _ = try await RenderProject(paths: f.sb.paths, motion: pipeline).run(projectDir: f.dir)
        }
    }

    @Test(.enabled(if: hasFFmpeg)) func aNamedPieceStillFails() async throws {
        let before = try await addThreeAndInvalidate()
        renderer.failing.withLock { $0["two"] = .page("boom") }
        await #expect(throws: PipelineError.self) { _ = try await pipeline.render(projectDir: f.dir, id: before[1].id) }
        await #expect(throws: PipelineError.self) { _ = try await pipeline.prepare(projectDir: f.dir, id: before[1].id) }
        await #expect(throws: PipelineError.self) { _ = try await pipeline.render(projectDir: f.dir) }
    }

    @Test func manyNotesPrintACount() {
        var s = RenderSummary(file: "x.mp4", seconds: 1, bytes: 1, codec: "hevc", width: 1, height: 1, preview: false,
                              captions: 0, gainDB: 0, elapsed: 1, speed: 1)
        s.notes = (1...8).map { "n\($0)" }
        let lines = s.humanLines.filter { $0.hasPrefix("note:") }
        #expect(lines.count == 6 && lines.last?.contains("3 more") == true)
    }

    @Test func orphanPartialsAreSwept() throws {
        let dir = f.dir.appendingPathComponent(MotionPieces.folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = dir.appendingPathComponent(".abc.partial-1.mov"), young = dir.appendingPathComponent(".abc.partial-2.mov")
        try Data("x".utf8).write(to: old)
        try Data("x".utf8).write(to: young)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path)
        MotionPipeline.sweepPartials(projectDir: f.dir)
        #expect(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: young.path))
    }
}

@Suite(.heavyMedia) struct StageLineTests {
    @Test func percentLinesAreThrottledToTenPercentSteps() {
        let seen = Mutex<[String]>([])
        let sink = StageLines.throttled { line in seen.withLock { $0.append(line) } }
        for i in 0...100 { sink("background: rendering \(i)%") }
        sink("matte a: segmenting raw.mp4")
        sink("matte a: 50%")
        let lines = seen.withLock { $0 }
        #expect(lines.filter { $0.hasPrefix("background") }.count == 11)
        #expect(lines.suffix(2) == ["matte a: segmenting raw.mp4", "matte a: 50%"])
    }
}
