import EditDayCore
import Foundation
import Testing
@testable import EditDayServices

@Suite struct MusicCatalogTests {
    static let body = Data("""
    {"results":[
     {"id":"a1","title":"Calm Day","creator":"Ada","url":"https://cdn.example.org/a1.mp3","foreign_landing_url":"https://example.org/a1",
      "license":"by","license_version":"4.0","filetype":"mp3","source":"freesound","duration":120000,"genres":["ambient"]},
     {"id":"a2","title":"Zero","creator":"Bo","url":"https://cdn.example.org/a2.mp32","license":"cc0","filetype":"mp32","duration":60000},
     {"id":"a3","title":"ShareAlike","url":"https://cdn.example.org/a3.mp3","license":"by-sa","license_version":"3.0","filetype":"mp3"},
     {"id":"a4","title":"NonCommercial","url":"https://cdn.example.org/a4.mp3","license":"by-nc","filetype":"mp3"},
     {"id":"a5","title":"Ogg","url":"https://cdn.example.org/a5.ogg","license":"by","filetype":"ogg"},
     {"id":"a6","title":"Local","url":"http://127.0.0.1/a6.mp3","license":"cc0","filetype":"mp3"}
    ]}
    """.utf8)

    @Test func keepsOnlyCommercialSafePlayableTracks() async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: Self.body)
        let found = try await OpenverseMusicClient(ledger: sb.ledger(), transport: t).search("calm", genre: "ambient")
        #expect(found.map(\.id) == ["a1", "a2"])
        #expect(found[0].license == "CC BY 4.0")
        #expect(found[0].credit == "Music: \"Calm Day\" by Ada (CC BY 4.0) https://example.org/a1")
        #expect(found[0].duration == 120)
        #expect(found[1].license == "CC0" && found[1].credit.isEmpty && found[1].fileExtension == "mp3")
        let query = try #require(t.requests.first?.url?.query)
        #expect(query.contains("category=music") && query.contains("license_type=commercial") && query.contains("q=calm%20ambient"))
        #expect(try sb.entries().map(\.service) == ["openverse.search"])
    }

    @Test func artistSearchSendsCreator() async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: Self.body)
        _ = try await OpenverseMusicClient(ledger: sb.ledger(), transport: t).search("", artist: "Ada")
        let query = try #require(t.requests.first?.url?.query)
        #expect(query.contains("creator=Ada") && !query.contains("q="))
    }

    @Test func filteredPageStillContinuesAtFixedEndpoint() async throws {
        let sb = try SearchSandbox()
        let body = Data("""
        {"next":"https://attacker.example/redirect?page=99","results":[
          {"id":"bad","url":"https://cdn.example.org/bad.mp3","license":"by-nc","filetype":"mp3"}
        ]}
        """.utf8)
        let transport = FakeTransport(body: body)
        let page = try await OpenverseMusicClient(ledger: sb.ledger(), transport: transport)
            .searchPage("calm", genre: "ambient", artist: "Ada", page: 2)
        #expect(page.tracks.isEmpty && page.nextPage == 3)
        let url = try #require(transport.requests.first?.url)
        #expect(url.host == "api.openverse.org" && url.pathComponents == ["/", "v1", "audio"])
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.contains(URLQueryItem(name: "page", value: "2")))
        #expect(query.contains(URLQueryItem(name: "creator", value: "Ada")))
    }

    @Test func limitsAndPageBoundsAreSafe() async throws {
        let sb = try SearchSandbox()
        let transport = FakeTransport(body: Self.body)
        let ledger = try sb.ledger()
        let client = OpenverseMusicClient(ledger: ledger, transport: transport)
        let negative = try await client.search("", limit: -1)
        #expect(negative.isEmpty)
        let page = try await client.searchPage("", page: -1)
        #expect(page.nextPage == nil)
        #expect(transport.requests.last?.url?.query?.contains("page=1") == true)
    }

    @Test func cacheDownloadsOnceAndClears() async throws {
        let sb = try SearchSandbox()
        let track = try #require(OpenverseMusicClient.track(.init(
            id: "a1/../x", title: "Calm: Day?", url: "https://cdn.example.org/a1.mp3", license: "cc0", filetype: "mp3")))
        let t = FakeTransport(body: Data(repeating: 1, count: 2048))
        let cache = MusicCache(paths: sb.paths, transport: t)
        let first = try await cache.fetch(track)
        let second = try await cache.fetch(track)
        #expect(first == second && t.requests.count == 1)
        #expect(first.lastPathComponent == "Calm Day [a1x].mp3")
        #expect(cache.usage().files == 1 && cache.usage().bytes == 2048)
        #expect(cache.clear() == 1 && cache.usage().files == 0)
    }

    @Test func cacheRejectsFailuresAndOversize() async throws {
        let sb = try SearchSandbox()
        let track = try #require(OpenverseMusicClient.track(.init(
            id: "b", title: "T", url: "https://cdn.example.org/b.mp3", license: "cc0", filetype: "mp3")))
        await #expect(throws: SearchError.http(service: "music download", status: 404)) {
            try await MusicCache(paths: sb.paths, transport: FakeTransport(status: 404)).fetch(track)
        }
        await #expect(throws: SearchError.tooLarge(maxBytes: MusicCache.maxBytes)) {
            try await MusicCache(paths: sb.paths, transport: FakeTransport(error: .tooLarge(maxBytes: MusicCache.maxBytes))).fetch(track)
        }
        #expect(MusicCache(paths: sb.paths).usage().files == 0)
    }
}
