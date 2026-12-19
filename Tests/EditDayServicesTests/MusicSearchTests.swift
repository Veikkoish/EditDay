import Foundation
import Testing
@testable import EditDayServices

@Suite struct MusicSearchTests {
    @Test func licensesAreExact() {
        #expect(CatalogLicense.parse("https://creativecommons.org/licenses/by/4.0/") == "CC BY 4.0")
        #expect(CatalogLicense.parse("https://creativecommons.org/publicdomain/zero/1.0/") == "CC0")
        for code in ["by-nc", "by-nd", "by-sa", "by-nc-nd", "by-nc-sa"] {
            #expect(CatalogLicense.parse("https://creativecommons.org/licenses/" + code + "/4.0/") == nil)
        }
        #expect(CatalogLicense.parse("https://example.org/licenses/by/4.0/") == nil)
    }

    @Test func rateLimitUsesRetryAfter() async throws {
        let sb = try SearchSandbox()
        let transport = FakeTransport(status: 429, retryAfter: "125")
        await #expect(throws: SearchError.rateLimited(service: "Jamendo", minutes: 3)) {
            try await JamendoMusicClient(secrets: sb.secrets(["JAMENDO_CLIENT_ID": "test"]), ledger: sb.ledger(), transport: transport).searchPage("rain")
        }
        #expect(SearchError.rateLimited(service: "Jamendo", minutes: 3).message == "Jamendo rate limit, try again in 3 min")
        #expect(try sb.entries().isEmpty)
    }

    @Test func missingKeySkipsSource() async throws {
        let sb = try SearchSandbox()
        let transport = FakeTransport()
        let search = MusicSearch(secrets: sb.secrets([:]), ledger: try sb.ledger(), transport: transport)
        let page = await search.search("rain", source: .jamendo)
        #expect(page.tracks.isEmpty && page.notes.count == 1 && transport.requests.isEmpty)
    }

    @Test func mergesAcrossSources() throws {
        var a = catalogTestTrack()
        a.id = "a"; a.title = "Rain"; a.artist = "Ada"
        var b = a
        b.id = "jamendo:1"; b.url = URL(fileURLWithPath: "/different"); b.artist = "ADA"
        var c = a
        c.id = "c"; c.title = "Wind"; c.url = URL(fileURLWithPath: "/wind")
        #expect(MusicSearch.merging([a], with: [b, c]).map(\.id) == ["a", "c"])
    }

    @Test func mapsProviderResults() async throws {
        let sb = try SearchSandbox()
        let jamendo = FakeTransport(body: Data("""
        {"results":[{"id":"12","name":"Rain","artist_name":"Ada","duration":12,
        "license_ccurl":"https://creativecommons.org/licenses/by/4.0/","audio":"https://example.org/a.mp3",
        "shareurl":"https://example.org/track"},{"id":"13","license_ccurl":"https://creativecommons.org/licenses/by-sa/4.0/",
        "audio":"https://example.org/b.mp3"}]}
        """.utf8))
        let page = try await JamendoMusicClient(secrets: sb.secrets(["JAMENDO_CLIENT_ID": "test"]), ledger: sb.ledger(), transport: jamendo)
            .searchPage("rain")
        #expect(page.tracks.map(\.id) == ["jamendo:12"])
        #expect(page.tracks.first?.credit == "Music: \"Rain\" by Ada (CC BY 4.0) https://example.org/track")
        let freesound = FakeTransport(body: Data("""
        {"results":[{"id":42,"name":"Rain","username":"Ada","license":"https://creativecommons.org/publicdomain/zero/1.0/",
        "previews":{"preview-hq-mp3":"https://example.org/preview.mp3"}}]}
        """.utf8))
        let sounds = try await FreesoundClient(secrets: sb.secrets(["FREESOUND_API_KEY": "test"]), ledger: sb.ledger(), transport: freesound)
            .searchPage("rain")
        #expect(sounds.tracks.first?.isSoundEffect == true)
        #expect(sounds.tracks.first?.url.lastPathComponent == "preview.mp3")
    }

    @Test func localFolderIsSearchedWithoutNetworkOrCopying() async throws {
        let sb = try SearchSandbox()
        let folder = sb.root.appendingPathComponent("soundtracks", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Rain-loop.mp3")
        try Data([1, 2, 3]).write(to: file)
        try Data().write(to: folder.appendingPathComponent("notes.txt"))
        let transport = FakeTransport()
        let search = MusicSearch(secrets: sb.secrets([:]), ledger: try sb.ledger(), transport: transport, localDirectory: folder)
        let page = await search.search("rain", source: .local)
        let track = try #require(page.tracks.first)
        #expect(page.tracks.count == 1 && track.url.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() && track.catalogSource == .local)
        #expect(track.license == "Permission unverified" && transport.requests.isEmpty)
        let result = try await MusicCache(paths: sb.paths, transport: transport).fetch(track)
        #expect(result.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() && transport.requests.isEmpty)
    }

    @Test func failedSourceKeepsOtherResults() async throws {
        let sb = try SearchSandbox()
        let transport = CatalogFixtureTransport()
        let page = await MusicSearch(secrets: sb.secrets([:]), ledger: try sb.ledger(), transport: transport,
                                     localDirectory: sb.root.appendingPathComponent("missing")).search("rain")
        #expect(page.tracks.map(\.id) == ["ccmixter:a"])
        #expect(page.notes.count == 3)
    }
}

private struct CatalogFixtureTransport: HTTPTransport {
    func send(_ request: URLRequest, maxBytes: Int) async throws(SearchError) -> HTTPResponse {
        if request.url?.host == "ccmixter.org" {
            return HTTPResponse(status: 200, body: Data("""
            [{"upload_id":"a","upload_name":"Rain","license_url":"https://creativecommons.org/publicdomain/zero/1.0/",
              "files":[{"download_url":"https://example.org/a.mp3"}]}]
            """.utf8))
        }
        return HTTPResponse(status: 503, body: Data())
    }
}
