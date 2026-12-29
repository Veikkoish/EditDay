import AppKit
import EditDayCore
@testable import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline

/// D6: `prepare` fills the cache without a history version; the preview resolves motion assets by hash.
@Suite(.heavyMedia) struct MotionPrepareTests {
    let f: SessionFixture
    let renderer = FakeMotionRenderer()
    let pipeline: MotionPipeline

    init() throws {
        f = try SessionFixture()
        pipeline = MotionPipeline(renderer: renderer, templatesDirectory: nil)
    }

    func addPiece() async throws -> Cutaway {
        let page = f.sb.root.appendingPathComponent("card.html")
        try Data("<html>x</html>".utf8).write(to: page)
        _ = try await pipeline.add(.init(html: page.path, startWord: 3, endWord: 6), paths: f.sb.paths, projectDir: f.dir)
        return try #require(try f.store.load().cutaways.first)
    }

    func motionFiles() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: f.dir.appendingPathComponent(MotionPieces.folder).path))
    }

    @Test func prepareWritesOnlyTheCacheAndThePreviewPicksItUp() async throws {
        let c = try await addPiece()
        try f.store.mutate(command: "trim") { p in
            p.cutaways[0].end = .word(5)
            return "trim"
        }
        let version = try f.store.load().version
        let recorded = f.dir.appendingPathComponent(try #require(c.asset))
        #expect(try RenderInputs.load(projectDir: f.dir).cutawayAssets[c.id] == recorded)  // new hash not cached yet
        let before = try motionFiles()

        let result = try await pipeline.prepare(projectDir: f.dir, id: c.id)
        #expect(result.status == "rendered" && result.asset != c.asset && renderer.count == 2)
        #expect(try f.store.load().version == version)  // no mutation, no history version
        let added = try motionFiles().subtracting(before)
        let movName = URL(fileURLWithPath: result.asset).lastPathComponent
        let sidecar = AssetSource.sidecarURL(for: f.dir.appendingPathComponent(result.asset)).lastPathComponent
        #expect(added == [movName, sidecar])
        #expect(try RenderInputs.load(projectDir: f.dir).cutawayAssets[c.id] == f.dir.appendingPathComponent(result.asset))

        // Again: cached, nothing rendered. eday render then records the same file.
        #expect(try await pipeline.prepare(projectDir: f.dir, id: c.id).status == "cached" && renderer.count == 2)
        _ = try await pipeline.ensureRendered(projectDir: f.dir)
        #expect(try f.store.load().cutaways.first?.asset == result.asset && renderer.count == 2)
    }

    @Test func gcKeepsAPreparedFileForItsGracePeriodOnly() async throws {
        let c = try await addPiece()
        try f.store.mutate(command: "trim") { p in
            p.cutaways[0].end = .word(5)
            return "trim"
        }
        let result = try await pipeline.prepare(projectDir: f.dir, id: c.id)
        let name = URL(fileURLWithPath: result.asset).lastPathComponent
        #expect(try !MotionGC.gc(projectDir: f.dir, dryRun: true).removed.contains { $0.hasSuffix(name) })
        // Unrecorded past the grace period: gc may delete it; the next eday render renders it again (no data loss).
        let later = Date().addingTimeInterval(MotionGC.grace + 1)
        #expect(try MotionGC.gc(projectDir: f.dir, dryRun: true, now: later).removed.contains { $0.hasSuffix(name) })
    }

    @Test func prepareRefusesUnknownOrNonMotionIds() async throws {
        _ = try await addPiece()
        await #expect(throws: PipelineError.self) { _ = try await pipeline.prepare(projectDir: f.dir, id: "nope") }
    }

    @Test func motionIgnoresCrop() async throws {
        let c = try await addPiece()
        try f.store.mutate(command: "crop") { p in
            var params = p.cutaways[0].params?.objectValue ?? [:]
            params["crop"] = .object(["x": .number(0), "y": .number(0), "w": .number(0.5), "h": .number(0.5)])
            p.cutaways[0].params = .object(params)
            return "crop"
        }
        let inputs = try RenderInputs.load(projectDir: f.dir)
        #expect(inputs.timeline.cutaways.first { $0.id == c.id }?.crop == nil)
    }

    @Test func backendConstantMatchesTheDefaultRenderer() {
        #expect(MotionRenderers.defaultBackend == MotionRenderers.default().backend)
        #expect(MotionSpikeRunner.backend == MotionRenderers.defaultBackend)
    }

    @Test func aRegularAppKeepsItsActivationPolicy() {
        #expect(WebFrameCapture.shouldProhibit(current: .regular) == false)
        #expect(WebFrameCapture.shouldProhibit(current: .regular, process: "eday"))
        #expect(WebFrameCapture.shouldProhibit(current: .accessory))
        #expect(WebFrameCapture.shouldProhibit(current: .prohibited))
    }
}

/// Data safety on a real project copy (`EDITDAY_T2_REAL_PROJECT`, never the original): opening a session writes
/// nothing, and motion pieces whose recorded hash is current preview their recorded asset.
@Suite(.heavyMedia, .serialized, .enabled(if: ProcessInfo.processInfo.environment["EDITDAY_T2_REAL_PROJECT"] != nil))
struct RealProjectSafetyTests {
    func hashes(_ dir: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = e?.nextObject() as? URL {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true,
                  url.lastPathComponent != ".lock" else { continue }
            out[url.path] = try Data(contentsOf: url)
        }
        return out
    }

    @Test func openingWritesNothingAndRecordedMotionPreviews() async throws {
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["EDITDAY_T2_REAL_PROJECT"]))
        let before = try hashes(dir)
        let s = try await ProjectSession.open(dir, watch: false)
        let content = await s.content
        await s.close()
        #expect(try hashes(dir) == before)
        for c in content.inputs.project.cutaways where c.kind == .motion {
            guard let asset = c.asset, let hash = c.params?["hash"]?.stringValue, asset.contains(hash) else { continue }
            let piece = try MotionPieces.resolve(c, inputs: content.inputs, projectDir: dir,
                                                 templates: MotionRenderers.templatesDirectory,
                                                 backend: MotionRenderers.defaultBackend)
            guard piece.hash == hash else { continue }  // stale: eday render would re-render it
            #expect(content.inputs.cutawayAssets[c.id]?.resolvingSymlinksInPath()
                == dir.appendingPathComponent(asset).resolvingSymlinksInPath())
        }
    }

    @Test func wordEditAndUndoOnARealProjectCopy() async throws {
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["EDITDAY_T2_REAL_PROJECT"]))
        let url = dir.appendingPathComponent(TranscriptFiles.wordsFile)
        let original = try TranscriptFiles.read(WordTranscript.self, url)
        let s = try await ProjectSession.open(dir, watch: false)
        let cardsBefore = await s.content.inputs.detailed.cards
        _ = try await s.setWordText(10, text: "EDITED", wordsDigest: await s.content.wordsDigest,
                                    expected: EditBase(await s.snapshot))
        let edited = try TranscriptFiles.read(WordTranscript.self, url)
        let differing = zip(original.words, edited.words).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        #expect(differing == [10] && edited.words[10].text == "EDITED")
        #expect(edited.words.map(\.start) == original.words.map(\.start) && edited.words.map(\.end) == original.words.map(\.end))
        let cardsAfter = await s.content.inputs.detailed.cards
        #expect(cardsAfter.map(\.start) == cardsBefore.map(\.start) && cardsAfter.map(\.end) == cardsBefore.map(\.end))
        _ = try await s.undo()
        #expect(try TranscriptFiles.read(WordTranscript.self, url) == original)
        await s.close()
    }
}

@Suite(.heavyMedia) struct MotionColorTests {
    /// The browser draws every CSS name, so none of them is a mistake.
    @Test(arguments: ["hotpink", "RebeccaPurple", "dodgerblue", "currentColor", "white", "#FFD60A", "rgb(1 2 3)"])
    func cssColorsAreColors(name: String) { #expect(MotionSettings.isColor(name)) }

    @Test(arguments: ["pinkish", "FFD60A", ""]) func otherWordsAreNot(name: String) { #expect(!MotionSettings.isColor(name)) }
}
