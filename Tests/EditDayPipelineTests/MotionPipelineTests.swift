import EditDayCore
@testable import EditDayGraphics
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// Writes a few bytes instead of running WebKit, and records the specs it was asked for.
final class FakeMotionRenderer: MotionRendering {
    let backend = "webkit-1"
    let specs = Mutex<[MotionSpec]>([])
    let failure: MotionError?

    init(failure: MotionError? = nil) { self.failure = failure }

    var count: Int { specs.withLock { $0.count } }

    func render(_ spec: MotionSpec, to url: URL, progress: (@Sendable (Double) -> Void)?)
        async throws(MotionError) -> MotionRenderReport
    {
        if let failure { throw failure }
        specs.withLock { $0.append(spec) }
        do { try Data("mov".utf8).write(to: url) } catch { throw .writer("\(error)") }
        return MotionRenderReport(frames: spec.frameCount, wallSeconds: 1.5, bytes: 3, alphaMode: "fake", backend: backend)
    }
}

@Suite(.heavyMedia) struct MotionPipelineTests {
    let f: SessionFixture
    let templates: URL
    let renderer = FakeMotionRenderer()
    let pipeline: MotionPipeline

    init() throws {
        f = try SessionFixture()
        templates = f.sb.root.appendingPathComponent("templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
        try Data("<html>one</html>".utf8).write(to: templates.appendingPathComponent("demo.html"))
        try Data(#"{"type":"object","required":["title"],"additionalProperties":false,"properties":{"title":{"type":"string"},"n":{"type":"integer"}}}"#.utf8)
            .write(to: templates.appendingPathComponent("demo.params.schema.json"))
        pipeline = MotionPipeline(renderer: renderer, templatesDirectory: templates)
    }

    func request(values: String? = #"{"title":"hi"}"#, cues: [String] = ["a=4"], template: String = "demo") -> MotionPipeline.AddRequest {
        .init(template: template, startWord: 3, endWord: 6, values: values, cues: cues)
    }

    @Test func listsTemplatesWithParams() {
        #expect(pipeline.templates().map(\.humanLine) == ["demo  n:integer  title*:string"])
    }

    @Test func addRendersAndRecordsOneVersion() async throws {
        let before = try f.store.load().version
        let summary = try await pipeline.add(request(), paths: f.sb.paths, projectDir: f.dir)
        let project = try f.store.load()
        #expect(project.version == before + 1)
        let c = try #require(project.cutaways.first)
        let hash = try #require(c.params?["hash"]?.stringValue)
        #expect(hash.count == 12 && c.kind == .motion && c.asset == "assets/motion/\(hash).mov")
        #expect(summary.id == c.id && summary.asset == c.asset)
        let spec = try #require(renderer.specs.withLock { $0.first })
        // words 3–6 = 3.5…5.5 s of an uncut source; word 4 starts 0.5 s into the piece.
        #expect(abs(spec.duration - 2) < 0.05 && spec.cues == ["a": 0.5] && spec.backdrop == .scrim)
        let sidecar = AssetSource.sidecarURL(for: f.dir.appendingPathComponent(c.asset ?? ""))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let source = try decoder.decode(AssetSource.self, from: Data(contentsOf: sidecar))
        #expect(source.service == "motion" && source.license == "own" && source.attribution == "demo")
        let inputs = try RenderInputs.load(projectDir: f.dir)
        #expect(inputs.timeline.cutaways.map(\.kind) == ["motion"])
    }

    @Test func invalidInputLeavesTheProjectAlone() async throws {
        let before = try f.store.load()
        let bad: [MotionPipeline.AddRequest] = [
            request(values: #"{}"#), request(values: #"{"title":3}"#), request(values: #"{"title":"a","x":1}"#),
            request(values: "[1]"), request(cues: ["a"]), request(cues: ["a=999"]), request(template: "nope"),
            .init(startWord: 0, endWord: 2), .init(template: "demo", startWord: 0, endWord: 2, values: #"{"title":"a"}"#, backdrop: "disco"),
        ]
        for r in bad {
            await #expect(throws: PipelineError.self) { try await pipeline.add(r, paths: f.sb.paths, projectDir: f.dir) }
        }
        #expect(try f.store.load() == before)
        #expect(renderer.count == 0)
    }

    /// The bundled templates left these out, drew them black or fell back to their own timing, without a word.
    @Test func whatATemplateCannotShowIsRefused() async throws {
        let bundled = MotionPipeline(renderer: renderer, templatesDirectory: MotionRenderers.templatesDirectory)
        func add(_ template: String, _ values: String, cues: [String] = []) async throws {
            _ = try await bundled.add(request(values: values, cues: cues, template: template), paths: f.sb.paths, projectDir: f.dir)
        }
        let before = try f.store.load()
        for (template, values, cues) in [("labeled-diagram", #"{"labels":["1","2","3","4","5"]}"#, []), ("equation-build", #"{"terms":[]}"#, []),
                                         ("text-card", #"{"text":"Hi","color":"banana"}"#, []), ("counter", #"{"to":5}"#, ["yaers=4"])] {
            await #expect(throws: PipelineError.self) { try await add(template, values, cues: cues) }
        }
        #expect(try f.store.load() == before)
        try await add("labeled-diagram", #"{"labels":["1","2","3","4"]}"#, cues: ["label3=5"])
        try await add("text-card", ##"{"text":"Hi","color":"#FFD60A"}"##)
        // One from before the limits still renders.
        let folder = try #require(MotionRenderers.templatesDirectory)
        let schema = try #require(try MotionTemplates.schema(for: "labeled-diagram", in: folder))
        #expect(MotionTemplates.problems(["labels": ["1", "2", "3", "4", "5"]], schema: schema).isEmpty)
    }

    /// Every cue a page reads is listed, and nothing else.
    @Test func bundledTemplatesListTheirCues() throws {
        let folder = try #require(MotionRenderers.templatesDirectory)
        for info in MotionTemplates.list(in: folder) {
            let page = try String(contentsOf: folder.appendingPathComponent("\(info.name).html"), encoding: .utf8)
            let read = Set(page.matches(of: /[^=] ?cue\('([a-zA-Z]+)'/).map { String($0.output.1) })
            let listed = Set((try #require(info.cues)).map { $0.trimmingCharacters(in: .decimalDigits) })
            #expect(listed == read, "\(info.name)")
        }
    }

    @Test func renderFailureIsTypedAndLeavesNoCutawayOrPage() async throws {
        let failing = MotionPipeline(renderer: FakeMotionRenderer(failure: .timeout(frame: 7)), templatesDirectory: templates)
        let page = f.sb.root.appendingPathComponent("outside.html")
        try Data("<html>x</html>".utf8).write(to: page)
        await #expect(throws: PipelineError.motion(.timeout(frame: 7))) {
            try await failing.add(.init(html: page.path, startWord: 3, endWord: 6), paths: f.sb.paths, projectDir: f.dir)
        }
        #expect(try f.store.load().cutaways.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.dir.appendingPathComponent("assets/motion/src/outside.html").path))
        #expect(PipelineError.motion(.unavailable("x")).exitCode == 3)
    }

    @Test func ensureRenderedIsIdempotentAndRedoesMissingFiles() async throws {
        _ = try await pipeline.add(request(), paths: f.sb.paths, projectDir: f.dir)
        let version = try f.store.load().version
        #expect(try await pipeline.ensureRendered(projectDir: f.dir) == [])
        let after = try f.store.load().version
        #expect(renderer.count == 1 && after == version)
        let asset = try #require(try f.store.load().cutaways.first?.asset)
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(asset))
        _ = try await pipeline.ensureRendered(projectDir: f.dir)
        let again = try f.store.load().version
        #expect(renderer.count == 2 && again == version)
    }

    @Test func recutChangesTheHashAndUndoReusesTheOldFile() async throws {
        _ = try await pipeline.add(request(), paths: f.sb.paths, projectDir: f.dir)
        let first = try #require(try f.store.load().cutaways.first)
        try f.store.mutate(command: "cut") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 3.0, out: 4.95)]
            return "cut"
        }
        _ = try await pipeline.ensureRendered(projectDir: f.dir)
        let second = try #require(try f.store.load().cutaways.first)
        #expect(second.asset != first.asset && renderer.count == 2)
        #expect(try f.store.historyFiles().values.contains { $0.contains("motion") && $0.contains("render") })
        try f.store.mutate(command: "uncut") { p in
            p.cuts = []
            return "uncut"
        }
        let result = try await pipeline.render(projectDir: f.dir)
        #expect(result.pieces.map(\.status) == ["cached"] && result.pieces.first?.wallSeconds == 1.5)
        let restored = try f.store.load().cutaways.first?.asset
        #expect(restored == first.asset && renderer.count == 2)
    }

    @Test func forceRendersAgainAndUnknownIdIsAnError() async throws {
        let added = try await pipeline.add(request(), paths: f.sb.paths, projectDir: f.dir)
        let result = try await pipeline.render(projectDir: f.dir, id: added.id, force: true)
        #expect(result.pieces.map(\.status) == ["rendered"] && renderer.count == 2)
        await #expect(throws: PipelineError.self) { _ = try await pipeline.render(projectDir: f.dir, id: "zz") }
    }

    @Test func cutCueIsDroppedWithANote() async throws {
        _ = try await pipeline.add(request(cues: ["a=4", "b=6"]), paths: f.sb.paths, projectDir: f.dir)
        try f.store.mutate(command: "cut") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 3.0, out: 4.95)]
            return "cut"
        }
        let notes = try await pipeline.ensureRendered(projectDir: f.dir)
        #expect(notes.contains { $0.contains("cue b dropped") })
    }

    @Test func aFullyCutPieceIsANoteNotAFailure() async throws {
        _ = try await pipeline.add(request(), paths: f.sb.paths, projectDir: f.dir)
        try f.store.mutate(command: "cut") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2.5)]
            return "cut"
        }
        let notes = try await pipeline.ensureRendered(projectDir: f.dir)
        #expect(notes.contains { $0.contains("not rendered") })
    }

    @Test func hashIsPortableAndTracksThePageBytes() throws {
        func piece(in dir: URL, html: String) throws -> MotionPiece {
            let src = dir.appendingPathComponent("assets/motion/src", isDirectory: true)
            try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try Data(html.utf8).write(to: src.appendingPathComponent("p.html"))
            let c = Cutaway(id: "m", start: .word(3), end: .word(6), kind: .motion,
                            params: .object(["html": .string("assets/motion/src/p.html")]))
            return try MotionPieces.resolve(c, inputs: try RenderInputs.load(projectDir: dir), projectDir: dir,
                                            templates: templates, backend: "webkit-1")
        }
        let copy = f.sb.root.appendingPathComponent("copy", isDirectory: true)
        try FileManager.default.copyItem(at: f.dir, to: copy)
        let a = try piece(in: f.dir, html: "one"), b = try piece(in: copy, html: "one")
        #expect(a.hash == b.hash && a.renderSpec.htmlPath != b.renderSpec.htmlPath)
        #expect(try piece(in: copy, html: "two").hash != a.hash)
    }

    @Test func bespokePathsMustStayInsideTheProject() throws {
        let outside = f.sb.root.appendingPathComponent("evil.html")
        try Data("x".utf8).write(to: outside)
        for path in [outside.path, "../evil.html"] {
            #expect(throws: PipelineError.self) { try MotionPieces.bespokePage(path, projectDir: f.dir) }
        }
    }

    @Test func listWarnsWhenTheRenderIsStale() async throws {
        let page = f.sb.root.appendingPathComponent("card.html")
        try Data("<html>x</html>".utf8).write(to: page)
        _ = try await pipeline.add(.init(html: page.path, startWord: 3, endWord: 6), paths: f.sb.paths, projectDir: f.dir)
        #expect(try CutawayList().run(projectDir: f.dir).warnings.isEmpty)
        try Data("<html>changed</html>".utf8).write(to: f.dir.appendingPathComponent("assets/motion/src/card.html"))
        #expect(try CutawayList().run(projectDir: f.dir).warnings.contains { $0.contains("stale") })
    }
}
