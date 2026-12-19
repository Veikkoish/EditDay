import EditDayCore
import Foundation
import Testing
@testable import EditDayServices

func catalogTestTrack() -> CatalogTrack {
    CatalogTrack(id: "a1/../x", title: "Calm: Day?", artist: "Ada", genres: [], duration: 120,
                 url: URL(string: "https://cdn.example.org/a1.mp3")!, pageURL: nil,
                 license: "CC0", credit: "", source: "jamendo", fileExtension: "mp3")
}

@Suite struct MusicCatalogTests {
    @Test func cacheDownloadsOnceAndClears() async throws {
        let sb = try SearchSandbox()
        let track = catalogTestTrack()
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
        let track = catalogTestTrack()
        await #expect(throws: SearchError.http(service: "music download", status: 404)) {
            try await MusicCache(paths: sb.paths, transport: FakeTransport(status: 404)).fetch(track)
        }
        await #expect(throws: SearchError.tooLarge(maxBytes: MusicCache.maxBytes)) {
            try await MusicCache(paths: sb.paths, transport: FakeTransport(error: .tooLarge(maxBytes: MusicCache.maxBytes))).fetch(track)
        }
        #expect(MusicCache(paths: sb.paths).usage().files == 0)
    }
}
