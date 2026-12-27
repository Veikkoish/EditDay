import EditDayCore
import EditDayServices
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// Answers by address; never touches the network.
private final class FakeWeb: HTTPTransport {
    enum Answer: Sendable { case body(Data, Int), fail(SearchError), hang }
    private let answers: Mutex<[(part: String, answer: Answer)]>
    private let seen = Mutex<[String]>([])
    var asked: [String] { seen.withLock { $0 } }

    init(_ answers: [(String, Answer)]) { self.answers = Mutex(answers.map { (part: $0.0, answer: $0.1) }) }

    func send(_ request: URLRequest, maxBytes: Int) async throws(SearchError) -> HTTPResponse {
        let url = request.url?.absoluteString ?? ""
        seen.withLock { $0.append(url) }
        switch answers.withLock({ $0.first { url.contains($0.part) }?.answer }) {
        case .body(let data, let status): return HTTPResponse(status: status, body: data)
        case .fail(let error): throw error
        case .hang:
            do { try await Task.sleep(for: .seconds(60)) } catch { throw .cancelled }
            throw .timedOut
        case nil: throw .http(service: "fake", status: 404)
        }
    }
}

@MainActor @Suite struct ImageSearchTests {
    private static let results = Data(#"""
    {"results":[
      {"id":"1","title":"Coil","url":"https://pics.example.com/coil.png","thumbnail":"https://api.example.com/thumb/1","foreign_landing_url":"https://example.com/coil",
       "license":"by-sa","license_version":"4.0","attribution":"\"Coil\" by Ann is licensed under CC BY-SA 4.0."},
      {"id":"2","title":"Phone","url":"https://pics.example.com/phone.svg","license":"cc0","license_version":"1.0"},
      {"id":"1","title":"Coil again","url":"https://pics.example.com/coil.png"}]}
    """#.utf8)

    private func search(_ f: SessionFixture, _ web: FakeWeb, key: Bool = false, source: ImageSearch.Source = .openverse) -> ImageSearch {
        let paths = f.sb.paths
        let search = ImageSearch(projectDir: f.dir) {
            AssetSearch(paths: paths, secrets: Secrets(environment: key ? ["BRAVE_API_KEY": "test"] : [:], paths: paths), transport: web)
        }
        search.source = source
        return search
    }

    private func downloaded(_ search: ImageSearch, _ index: Int) async throws -> URL {
        try await withCheckedContinuation { done in search.download(search.results[index]) { done.resume(returning: $0) } }.get()
    }

    private func settle(_ search: ImageSearch, until done: () -> Bool) async {
        for _ in 0..<1000 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aPictureIsFoundAddedAndReplacedWithItsCredit() async throws {
        let f = try SessionFixture()
        let web = FakeWeb([("v1/images", .body(Self.results, 200)), ("thumb/1", .body(CutawayUseCaseTests.png, 200)),
                           ("coil.png", .body(CutawayUseCaseTests.png, 200)), ("phone.svg", .body(Data("<svg/>".utf8), 200))])
        let search = search(f, web)
        search.query = " coil "
        #expect(web.asked.isEmpty)
        search.search()
        await settle(search) { search.thumbnails["1"] != nil }
        #expect(search.phase == .found && search.results.map(\.id) == ["1", "2"])
        #expect(search.results[0].license == "BY-SA 4.0" && web.asked.first?.contains("q=coil") == true)
        #expect(!FileManager.default.fileExists(atPath: f.dir.appendingPathComponent(AssetSearch.file).path), "that file belongs to eday assets")

        #expect(search.results[0].licenseLine == "Openverse · BY-SA 4.0 · \"Coil\" by Ann" && search.results[0].page != nil)
        #expect(AssetCandidate(id: "x", service: "brave", title: "", url: "", pageURL: "file:///etc/hosts", license: "unknown (review)", mediaType: .photo).page == nil)

        let session = try await ProjectSession.open(f.dir, watch: false)
        let file = try await downloaded(search, 0)
        let digest = await session.content.wordsDigest
        try await session.addCutaway(file: file, over: 1...2, wordsDigest: digest, expected: await session.state().base)
        try await session.addCutaway(file: file, at: 4, expected: await session.state().base)
        let added = try f.store.load().cutaways
        #expect(added[0].start == .word(1) && added[0].end == .word(2) && added[1].manualRange == 3...6 && Set(added.map(\.asset)).count == 1)
        let source = try #require(AssetSource.load(for: file))
        #expect(source.service == "openverse" && source.license == "BY-SA 4.0" && source.query == "coil" && source.pageURL == "https://example.com/coil")
        #expect(source.attribution?.contains("by Ann") == true)

        try await session.swapCutawayAsset(id: added[1].id, file: file, expected: await session.state().base)
        #expect(AssetSource.load(for: file) == source)
        let refused = await #expect(throws: PipelineError.self) { try await downloaded(search, 1) }
        #expect(refused?.message == "This is not a picture EditDay can use. Pick another." && search.downloading == nil)
    }

    @Test func picturesOverWordsNeedWordsThatAreInTheVideo() async throws {
        let f = try SessionFixture()
        let file = f.sb.root.appendingPathComponent("p.png")
        try CutawayUseCaseTests.png.write(to: file)
        let session = try await ProjectSession.open(f.dir, watch: false)
        let digest = await session.content.wordsDigest
        try await session.removeWords(0...1, wordsDigest: digest)
        await #expect(throws: PipelineError.self) {
            try await session.addCutaway(file: file, over: 0...1, wordsDigest: digest, expected: await session.state().base)
        }
        await #expect(throws: PipelineError.self) {
            try await session.addCutaway(file: file, over: 2...3, wordsDigest: "old", expected: await session.state().base)
        }
        #expect(try f.store.load().cutaways.isEmpty)
        try await session.addCutaway(file: file, over: 0...3, wordsDigest: digest, expected: await session.state().base)
        let added = try #require(try f.store.load().cutaways.first)
        #expect(added.start == .word(2) && added.end == .word(3))
        _ = try await session.undo()
        #expect(try f.store.load().cutaways.isEmpty)
    }

    @Test(arguments: [
        (FakeWeb.Answer.fail(.offline), "offline"), (.fail(.timedOut), "too long"), (.body(Data(), 500), "HTTP 500"),
        (.body(Data(), 429), "no more searches"), (.body(Data("?".utf8), 200), "cannot read"),
    ]) fileprivate func problemsAreExplained(answer: FakeWeb.Answer, expected: String) async throws {
        let f = try SessionFixture()
        let search = search(f, FakeWeb([("v1/images", answer)]))
        search.query = "coil"
        search.search()
        await settle(search) { search.phase != .searching }
        guard case .failed(let message) = search.phase else { Issue.record("no failure: \(search.phase)"); return }
        #expect(message.contains(expected) && !message.contains("--"), "\(message)")
    }

    @Test func nothingFoundEmptyQueriesAndTheMissingKey() async throws {
        let f = try SessionFixture()
        let web = FakeWeb([("v1/images", .body(Data(#"{"results":[]}"#.utf8), 200))])
        let search = search(f, web)
        search.query = "  "
        search.search()
        #expect(search.phase == .idle && web.asked.isEmpty)
        search.query = "zzz"
        search.search()
        await settle(search) { search.phase != .searching }
        #expect(search.phase == .nothing(query: "zzz"))
        // Another source searches by itself.
        search.source = .brave
        #expect(search.phase == .searching)
        await settle(search) { search.phase != .searching }
        guard case .failed(let message) = search.phase else { Issue.record("no failure"); return }
        #expect(message.contains("BRAVE_API_KEY") && web.asked.count == 1)
    }

    private static let webResults = Data(#"""
    {"results":[{"title":"Web coil","url":"https://shop.example.com","source":"shop.example.com","properties":{"url":"https://shop.example.com/c.jpg","width":1600,"height":900}},
      {"title":"The same file","url":"https://x.example.com","properties":{"url":"https://pics.example.com/coil.png"}}]}
    """#.utf8)

    @Test func everySourceIsAskedOnceForTheSameWords() async throws {
        let f = try SessionFixture()
        let web = FakeWeb([("v1/images/search", .body(Self.webResults, 200)), ("v1/images", .body(Self.results, 200))])
        let search = search(f, web, key: true, source: ImageSearch(projectDir: f.dir, paths: f.sb.paths).source)
        #expect(search.source == .all)
        func searches() -> Int { web.asked.filter { $0.contains("q=") }.count }
        search.query = "coil"
        search.search()
        await settle(search) { search.results.count >= 3 && !search.waiting }
        #expect(Set(search.results.map(\.title)).isSuperset(of: ["Phone", "Web coil"]) && search.results.count == 3 && search.problem == nil)
        #expect(search.results.first { $0.title == "Web coil" }?.size == "1600 × 900" && search.results.first { $0.title == "Phone" }?.size == nil)
        #expect(searches() == 2)
        search.selected = "2"
        search.source = .openverse
        await settle(search) { search.phase == .found }
        #expect(search.results.map(\.service) == ["openverse", "openverse"] && search.selected == "2")
        search.source = .brave
        await settle(search) { search.phase == .found }
        #expect(search.results.map(\.service) == ["brave", "brave"])
        #expect(searches() == 2, "it was paid for already")
        search.query = "motor"
        search.search()
        await settle(search) { search.phase == .found }
        #expect(searches() == 3)
    }

    @Test func previewsDoNotWaitForASlowSource() async throws {
        let f = try SessionFixture()
        let web = FakeWeb([("images/search", .hang), ("v1/images", .body(Self.results, 200)), ("thumb/1", .body(CutawayUseCaseTests.png, 200))])
        let search = search(f, web, key: true, source: .all)
        search.query = "coil"
        search.search()
        await settle(search) { search.thumbnails["1"] != nil }
        #expect(search.thumbnails["1"] != nil && search.waiting && search.phase == .found)
        #expect(web.asked.filter { $0.contains("thumb/1") }.count == 1)
        search.cancel()
        #expect(!search.waiting)
    }

    @Test func oneSourceInTroubleDoesNotHideTheOther() async throws {
        let f = try SessionFixture()
        let web = FakeWeb([("v1/images", .body(Self.results, 200))])
        let search = search(f, web, source: .all)
        search.query = "coil"
        search.search()
        await settle(search) { search.problem != nil }
        #expect(search.phase == .found && search.results.count == 2 && search.problem?.contains("BRAVE_API_KEY") == true)
        // Offline is said once for both.
        let offline = self.search(f, FakeWeb([("images", .fail(.offline))]), key: true, source: .all)
        offline.query = "coil"
        offline.search()
        await settle(offline) { offline.phase != .searching }
        #expect(offline.phase == .failed("You are offline. Connect to the internet and try again."))
    }

    @Test func aNewSearchReplacesTheOneUnderWay() async throws {
        let f = try SessionFixture()
        let web = FakeWeb([("q=slow", .hang), ("q=coil", .body(Self.results, 200))])
        let search = search(f, web)
        search.query = "slow"
        search.search()
        await settle(search) { web.asked.count == 1 }
        search.query = "coil"
        search.search()
        await settle(search) { search.phase == .found }
        #expect(search.results.count == 2)
        search.query = "slow"
        search.search()
        await settle(search) { web.asked.contains { $0.contains("q=slow") } && search.phase == .searching }
        search.cancel()
        try await Task.sleep(for: .milliseconds(50))
        #expect(search.phase == .idle, "a cancelled search is not an error")
    }

    @Test func aDoubleClickPaysOnceAndAnAbandonedSearchIsStillCounted() async throws {
        let f = try SessionFixture()
        let web = FakeWeb([("images/search", .hang)])
        let search = search(f, web, key: true)
        (search.query, search.source) = ("coil", .brave)
        search.search()
        search.search()
        await settle(search) { !web.asked.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        #expect(web.asked.count == 1)
        search.cancel()
        let ledger = f.sb.paths.usageFile
        await settle(search) { (try? String(contentsOf: ledger, encoding: .utf8))?.contains("brave.search") == true }
        #expect(try String(contentsOf: ledger, encoding: .utf8).components(separatedBy: "brave.search").count == 2)
    }

    @Test func aStoppedDownloadWritesAndSaysNothing() async throws {
        let f = try SessionFixture()
        let web = FakeWeb([("v1/images", .body(Self.results, 200)), ("coil.png", .hang)])
        let search = search(f, web)
        search.query = "coil"
        search.search()
        await settle(search) { search.phase == .found }
        search.download(search.results[0]) { _ in Issue.record("a stopped download reported") }
        await settle(search) { web.asked.contains { $0.contains("coil.png") } }
        await search.stopDownload()
        #expect(search.downloading == nil && !FileManager.default.fileExists(atPath: f.dir.appendingPathComponent("assets/photo").path))
    }

    /// The project can be edited while a picture downloads; it still goes where it was put.
    @Test func thePlaceIsFoundAgainAfterAnEdit() async throws {
        let f = try SessionFixture()
        let file = f.sb.root.appendingPathComponent("p.png")
        try CutawayUseCaseTests.png.write(to: file)
        let session = try await ProjectSession.open(f.dir, watch: false)
        let digest = await session.content.wordsDigest
        let before = await session.content
        let late = PicturePlace.playhead(5, in: before), early = PicturePlace.playhead(before.transcript[0].outputStart! + 0.05, in: before)
        try await session.removeWords(0...1, wordsDigest: digest)
        let after = await session.content
        guard case .playhead(let time, _) = try late.now(in: after) else { Issue.record("not a playhead"); return }
        #expect(abs(time - (5 - (before.duration - after.duration))) < 0.01)
        #expect(throws: PipelineError.self) { try early.now(in: after) }

        try await session.addCutaway(file: file, at: 1, expected: await session.state().base)
        let old = try #require(await session.content.inputs.project.cutaways.first)
        let replace = PicturePlace.replace(id: old.id, asset: old.asset)
        #expect(try replace.now(in: await session.content) == replace)
        try await session.removeCutaway(id: old.id, expected: await session.state().base)
        try (CutawayUseCaseTests.png + Data([9])).write(to: file)
        try await session.addCutaway(file: file, at: 2, expected: await session.state().base)
        let reused = await session.content
        #expect(reused.inputs.project.cutaways.first?.id == old.id)
        #expect(throws: PipelineError.self) { try replace.now(in: reused) }
    }
}
