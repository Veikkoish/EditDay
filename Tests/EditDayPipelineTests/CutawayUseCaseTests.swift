import CoreGraphics
import EditDayCore
import EditDayServices
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct CutawayUseCaseTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("EditDayMediaTests/Fixtures")
    static let png = (try? Data(contentsOf: fixtures.appendingPathComponent("still64.png"))) ?? Data()

    func outsideFile(_ f: SessionFixture, _ name: String) throws -> URL {
        let url = f.sb.root.appendingPathComponent(name)
        try Self.png.write(to: url)
        return url
    }

    @Test func addCopiesOutsideFileListAndRemove() throws {
        let f = try SessionFixture()
        let file = try outsideFile(f, "desk.png")
        let edit = CutawayEdit(paths: f.sb.paths)
        let added = try edit.add(.init(startWord: 0, endWord: 2, asset: file.path, motion: "slow-push"), projectDir: f.dir)
        #expect(added.id == "c1" && added.copied && added.asset == "assets/photo/desk.png")
        let asset = f.dir.appendingPathComponent("assets/photo/desk.png")
        let sidecar = try String(contentsOf: AssetSource.sidecarURL(for: asset), encoding: .utf8)
        #expect(sidecar.contains("\"local\""))
        #expect(try f.store.historyFiles().values.contains { $0.contains("cutaway") })

        let list = try CutawayList().run(projectDir: f.dir)
        #expect(list.dropped.isEmpty && list.cutaways.map(\.id) == ["c1"])
        #expect(list.cutaways.first?.outputStart != nil)

        let removed = try edit.remove(id: "c1", projectDir: f.dir)
        #expect(removed.version == added.version + 1)
        #expect(try f.store.load().cutaways.isEmpty)
        #expect(FileManager.default.fileExists(atPath: asset.path))
    }

    @Test func projectRelativeAssetIsNotCopied() throws {
        let f = try SessionFixture()
        let inbox = f.dir.appendingPathComponent("assets/inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.fixtures.appendingPathComponent("rotated.mp4"), to: inbox.appendingPathComponent("clip.mp4"))
        let added = try CutawayEdit(paths: f.sb.paths).add(
            .init(startWord: 3, endWord: 6, asset: "assets/inbox/clip.mp4", assetIn: 2), projectDir: f.dir)
        #expect(!added.copied && added.asset == "assets/inbox/clip.mp4")
        let c = try #require(try f.store.load().cutaways.first)
        #expect(c.kind.rawValue == "video" && c.params?["in"]?.doubleValue == 2)
    }

    @Test func nameCollisionGetsAFreeName() throws {
        let f = try SessionFixture()
        let file = try outsideFile(f, "desk.png")
        let edit = CutawayEdit(paths: f.sb.paths)
        _ = try edit.add(.init(startWord: 0, endWord: 2, asset: file.path), projectDir: f.dir)
        let same = try edit.add(.init(startWord: 3, endWord: 6, asset: file.path), projectDir: f.dir)
        #expect(same.id == "c2" && same.asset == "assets/photo/desk.png" && !same.copied)
        try (Self.png + Data([9])).write(to: file)
        let different = try edit.add(.init(startWord: 3, endWord: 6, asset: file.path), projectDir: f.dir)
        #expect(different.id == "c3" && different.asset == "assets/photo/desk-2.png" && different.copied)
    }

    @Test func invalidRequestsChangeNothing() throws {
        let f = try SessionFixture()
        let file = try outsideFile(f, "desk.png")
        let before = try f.store.load().version
        let edit = CutawayEdit(paths: f.sb.paths)
        let bad: [CutawayEdit.AddRequest] = [
            .init(startWord: 3, endWord: 1, asset: file.path),
            .init(startWord: 0, endWord: 99, asset: file.path),
            .init(startWord: 0, endWord: 2, asset: "missing.png"),
            .init(startWord: 0, endWord: 2, asset: file.path, kind: "video"),
            .init(startWord: 0, endWord: 2, asset: file.path, motion: "spin"),
            .init(startWord: 0, endWord: 2, asset: file.path, assetIn: 1),
        ]
        for request in bad {
            #expect(throws: PipelineError.self) { _ = try edit.add(request, projectDir: f.dir) }
        }
        #expect(throws: PipelineError.self) { _ = try edit.remove(id: "nope", projectDir: f.dir) }
        #expect(try f.store.load().version == before)
        #expect(!FileManager.default.fileExists(atPath: f.dir.appendingPathComponent("assets/photo/desk.png").path))
    }

    /// They used to be added and then left out of the video, with a note only in the render's output.
    @Test func filesThatDoNotOpenAreRefused() async throws {
        let f = try SessionFixture()
        let before = try f.store.load()
        for name in ["text.png", "text.mp4", "cut.png"] {
            let file = f.sb.root.appendingPathComponent(name)
            try (name == "cut.png" ? Self.png.prefix(60) : Data("hello".utf8)).write(to: file)
            #expect(throws: PipelineError.self) {
                _ = try CutawayEdit(paths: f.sb.paths).add(.init(startWord: 0, endWord: 2, asset: file.path), projectDir: f.dir)
            }
            #expect(throws: PipelineError.self) { _ = try CutawayEdit(paths: f.sb.paths).importAsset(file, kind: nil, projectDir: f.dir) }
            #expect(!FileManager.default.fileExists(atPath: f.dir.appendingPathComponent("assets/photo/\(name)").path))
        }
        #expect(try f.store.load() == before)
        // One that breaks later, or was added by an older version, is found before export.
        let good = try outsideFile(f, "desk.png")
        let added = try CutawayEdit(paths: f.sb.paths).add(.init(startWord: 0, endWord: 2, asset: good.path), projectDir: f.dir)
        #expect(try !ExportChecks.run(projectDir: f.dir).issues.contains { $0.kind == .unreadableFile })
        try Data("hello".utf8).write(to: f.dir.appendingPathComponent(#require(added.asset)))
        #expect(try ExportChecks.run(projectDir: f.dir).issues.contains { $0.kind == .unreadableFile })
    }

    @Test func addReportsDroppedAndTruncatedCutaways() throws {
        let f = try SessionFixture()
        let file = try outsideFile(f, "desk.png")
        let edit = CutawayEdit(paths: f.sb.paths)
        let short = try edit.add(.init(startWord: 0, endWord: 0, asset: file.path), projectDir: f.dir)
        #expect(!short.lines.contains { $0.contains("shorter than") })
        let long = try edit.add(.init(startWord: 0, endWord: 6, asset: file.path), projectDir: f.dir)
        #expect(long.lines.contains { $0.contains("c1") })
        let later = try edit.add(.init(startWord: 3, endWord: 6, asset: file.path), projectDir: f.dir)
        #expect(later.lines.contains { $0.hasPrefix("note: cutaway c2: truncated to") })
    }

    @Test func droppedNotesReachTheRenderSummary() throws {
        let f = try SessionFixture()
        let file = try outsideFile(f, "desk.png")
        _ = try CutawayEdit(paths: f.sb.paths).add(.init(startWord: 0, endWord: 0, asset: file.path), projectDir: f.dir)
        let notes = RenderProject.summaryNotes(inputs: try RenderInputs.load(projectDir: f.dir), render: ["later"])
        #expect(notes == ["later"])
    }

    @Test func escapingAssetIsDropped() throws {
        let f = try SessionFixture()
        let file = try outsideFile(f, "desk.png")
        let dir = f.dir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link.png"), withDestinationURL: file)
        try f.store.mutate(command: "test") { p in
            p.cutaways.append(Cutaway(id: "e1", start: .word(3), end: .word(6), kind: CutawayKind(rawValue: "photo"),
                                      asset: "assets/link.png"))
            return "link"
        }
        let inputs = try RenderInputs.load(projectDir: f.dir)
        #expect(inputs.timeline.cutaways.isEmpty)
        #expect(inputs.detailed.droppedCutaways.map(\.note) == ["cutaway e1: asset outside the project"])
    }

    @Test func linkToOutsideFileIsCopied() throws {
        let f = try SessionFixture()
        let file = try outsideFile(f, "desk.png")
        let inbox = f.dir.appendingPathComponent("assets/inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: inbox.appendingPathComponent("link.png"), withDestinationURL: file)
        let added = try CutawayEdit(paths: f.sb.paths).add(
            .init(startWord: 3, endWord: 6, asset: "assets/inbox/link.png"), projectDir: f.dir)
        #expect(added.copied && added.asset == "assets/photo/link.png")
        #expect(try Data(contentsOf: f.dir.appendingPathComponent("assets/photo/link.png")) == Self.png)
    }

    @Test func stillDecodeSideIsCapped() {
        #expect(RenderLayerProvider.decodeSide(frame: .init(width: 1080, height: 100_000)) == 4096)
        #expect(RenderLayerProvider.decodeSide(frame: .init(width: 1000, height: 500)) == 1040)
        #expect(RenderLayerProvider.decodeLimit(canvas: .init(width: 1080, height: 1920)) == 4096)
        #expect(RenderLayerProvider.decodeLimit(canvas: .init(width: 1920, height: 1080)) == 4096)
    }

    /// A horizontal photo that fills an upright 4K video is wider than the usual bound; at the bound it would be enlarged.
    @Test func horizontalPhotoIsNotEnlargedIn4K() throws {
        let f = try SessionFixture()
        let context = try #require(CGContext(data: nil, width: 6000, height: 4000, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let file = f.dir.appendingPathComponent("wide.jpg")
        let out = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(out, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(out))
        let still = RenderLayerProvider.Still(url: file, placement: .fullFrame)
        let usual = try #require(RenderLayerProvider.image(still, canvas: CGSize(width: 1080, height: 1920)))
        #expect(usual.image.width <= 4096 && usual.image.height >= 1920)
        let large = try #require(RenderLayerProvider.image(still, canvas: CGSize(width: 2160, height: 3840)))
        #expect(large.image.height >= 3840, "\(large.image.height)")
    }

    @Test func listSurfacesDroppedCutaways() throws {
        let f = try SessionFixture()
        let file = try outsideFile(f, "desk.png")
        _ = try CutawayEdit(paths: f.sb.paths).add(.init(startWord: 0, endWord: 0, asset: file.path), projectDir: f.dir)
        try f.store.mutate(command: "test") { p in
            p.cutaways.append(Cutaway(id: "m1", start: .word(3), end: .word(6), kind: CutawayKind(rawValue: "text")))
            return "text"
        }
        let list = try CutawayList().run(projectDir: f.dir)
        #expect(Set(list.dropped.map(\.reason)) == [.unsupportedKind])
        #expect(list.cutaways.first { $0.id == "c1" }?.outputStart != nil)
        let lines = list.humanLines
        #expect(!lines.contains { $0.contains("shorter than") })
        #expect(lines.contains { $0.hasPrefix("not rendered: cutaway m1: kind text") })
        let json = String(decoding: try JSONEncoder().encode(list), as: UTF8.self)
        #expect(json.contains("unsupportedKind"))
    }
}

@Suite(.heavyMedia) struct CutawaySuggestTests {
    struct FakeFootage: FootageSearching {
        func search(_ query: String, limit: Int) async throws(PipelineError) -> [BrollHit] {
            query == "the terminal" ? [BrollHit(path: "/footage/term.mov", start: 12.5, end: 16, score: 1)] : []
        }
    }

    @Test func markersInboxAndFootage() async throws {
        let f = try SessionFixture()
        try "hello there friend\n\n[broll: the terminal]\nsecond part here now\n"
            .write(to: f.dir.appendingPathComponent("script.md"), atomically: true, encoding: .utf8)
        try f.store.mutate(command: "test") { p in
            p.script = ScriptLink(path: "script.md")
            return "script"
        }
        let inbox = f.dir.appendingPathComponent("assets/inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try CutawayUseCaseTests.png.write(to: inbox.appendingPathComponent("friend-photo.png"))
        try CutawayUseCaseTests.png.write(to: inbox.appendingPathComponent("unrelated.png"))

        let result = try await CutawaySuggest(footage: FakeFootage()).run(projectDir: f.dir)
        #expect(result.suggestions.count == 2)
        #expect(result.notes.contains { $0.contains("without a match: unrelated.png") })
        let inboxHit = try #require(result.suggestions.first { $0.reason == "inbox: friend-photo.png" })
        #expect(inboxHit.startWord == 2 && inboxHit.asset == "assets/inbox/friend-photo.png" && inboxHit.kind == "photo")
        let marker = try #require(result.suggestions.first { $0.reason == "broll: the terminal" })
        #expect(marker.startWord == 3 && marker.endWord == 6)
        #expect(marker.asset == "/footage/term.mov" && marker.kind == "video" && marker.assetIn == 12.5)
        #expect(result.humanLines.contains { $0.contains("--in 12.5") })
    }
}

@Suite(.heavyMedia) struct CutawaySuggestRetakeTests {
    @Test func matchesAndExtendsOverKeptWordsOnly() async throws {
        let f = try SessionFixture()
        let words = [
            Word(text: "second", start: 0.2, end: 0.6), Word(text: "part", start: 0.7, end: 1.1),
            Word(text: "um", start: 1.2, end: 1.6),
            Word(text: "here", start: 1.7, end: 2.1), Word(text: "now", start: 2.2, end: 2.6),
            Word(text: "second", start: 3.5, end: 3.9), Word(text: "part", start: 4.0, end: 4.4),
            Word(text: "here", start: 4.5, end: 4.9), Word(text: "now", start: 5.0, end: 5.5),
        ]
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: words),
                                  to: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        try "[broll: the terminal]\nsecond part here now\n"
            .write(to: f.dir.appendingPathComponent("script.md"), atomically: true, encoding: .utf8)
        // The later take and the "um" are cut.
        try f.store.mutate(command: "test") { p in
            p.script = ScriptLink(path: "script.md")
            p.cuts = [Cut(id: "k1", source: "a", in: 0, out: 1.15), Cut(id: "k2", source: "a", in: 1.65, out: 3.0)]
            return "cuts"
        }
        let result = try await CutawaySuggest(footage: CutawaySuggestTests.FakeFootage()).run(projectDir: f.dir)
        let s = try #require(result.suggestions.first)
        #expect(s.startWord == 0 && s.endWord == 4)
        #expect(s.text == "second part here now")
    }
}

@Suite(.heavyMedia) struct AssetSearchUseCaseTests {
    final class Fake: HTTPTransport {
        let requests = Mutex<Int>(0)
        let result: Result<HTTPResponse, SearchError>
        init(_ result: Result<HTTPResponse, SearchError>) { self.result = result }
        func send(_ request: URLRequest, maxBytes: Int) async throws(SearchError) -> HTTPResponse {
            requests.withLock { $0 += 1 }
            return try result.get()
        }
    }

    static let key = "pipeline-secret-456"

    func search(_ f: SessionFixture, _ t: Fake, keys: [String: String]) -> AssetSearch {
        AssetSearch(paths: f.sb.paths, secrets: Secrets(environment: keys, paths: f.sb.paths), transport: t)
    }

    @Test func searchThenFetch() async throws {
        let f = try SessionFixture()
        let json = #"{"data":[{"id":"g","title":"cat","images":{"original":{"mp4":"https://media.example.com/g.mp4"}}}]}"#
        let t = Fake(.success(HTTPResponse(status: 200, body: Data(json.utf8))))
        let found = try await search(f, t, keys: ["GIPHY_API_KEY": Self.key])
            .search("cat", source: "giphy", limit: 3, projectDir: f.dir)
        #expect(found.candidates.count == 1)
        let saved = try String(contentsOf: f.dir.appendingPathComponent("derived/candidates.json"), encoding: .utf8)
        #expect(!saved.contains(Self.key))

        let mp4 = Data([0, 0, 0, 0x18]) + Data("ftypisom".utf8) + Data(repeating: 2, count: 32)
        let dl = Fake(.success(HTTPResponse(status: 200, body: mp4)))
        let fetched = try await search(f, dl, keys: [:]).fetch(1, projectDir: f.dir)
        #expect(fetched.asset.hasPrefix("assets/video/") && fetched.service == "giphy")
        let usage = try String(contentsOf: f.sb.paths.usageFile, encoding: .utf8)
        #expect(usage.contains("giphy.search") && usage.contains("giphy.download") && !usage.contains(Self.key))
        await #expect(throws: PipelineError.user("pick a result from 1 to 1")) {
            _ = try await search(f, dl, keys: [:]).fetch(2, projectDir: f.dir)
        }
    }

    @Test(arguments: ["brave", "giphy"]) func missingKeyIsAOneLineHint(_ source: String) async throws {
        let f = try SessionFixture()
        let t = Fake(.failure(.transport("unexpected")))
        do throws(PipelineError) {
            _ = try await search(f, t, keys: [:]).search("cat", source: source, limit: 3, projectDir: f.dir)
            Issue.record("expected an error")
        } catch {
            let message = error.message
            #expect(message.contains("_API_KEY is not set") && !message.contains("\n"))
        }
        #expect(t.requests.withLock { $0 } == 0)
    }

    @Test(arguments: ["pixabay", "pexels"]) func pendingSources(_ source: String) async throws {
        let f = try SessionFixture()
        let t = Fake(.failure(.transport("unexpected")))
        await #expect(throws: PipelineError.self) {
            _ = try await search(f, t, keys: [:]).search("cat", source: source, limit: 3, projectDir: f.dir)
        }
        #expect(t.requests.withLock { $0 } == 0)
    }

    @Test func doctorWarnsOnPendingKeys() throws {
        let sb = try Sandbox()
        let checks = Doctor(paths: sb.paths, secrets: Secrets(environment: [:], paths: sb.paths), searchDirs: [], environment: [:])
            .run().checks
        for key in ["PIXABAY_API_KEY", "PEXELS_API_KEY"] {
            #expect(checks.first { $0.name == key }?.level == .warn)
        }
    }
}
