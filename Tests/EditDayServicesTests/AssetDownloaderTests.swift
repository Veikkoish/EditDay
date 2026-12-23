import EditDayCore
import Foundation
import Testing
@testable import EditDayServices

@Suite struct AssetDownloaderTests {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 1, count: 64)
    static let mp4 = Data([0, 0, 0, 0x18]) + Data("ftypmp42".utf8) + Data(repeating: 1, count: 64)

    func candidate(_ url: String, service: String = "giphy") -> AssetCandidate {
        AssetCandidate(id: "1", service: service, title: "t", url: url, pageURL: "https://example.com/p?api_key=sekrit",
                       license: "CC0", attribution: "Ada", mediaType: .photo)
    }

    func files(in dir: URL) -> [String] {
        (FileManager.default.enumerator(atPath: dir.path)?.allObjects as? [String] ?? [])
            .filter { $0.contains(".") }.sorted()
    }

    @Test func writesPhotoAndSidecar() async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: Self.png)
        let path = try await AssetDownloader(ledger: sb.ledger(), transport: t)
            .fetch(candidate("https://cdn.example.com/a.exe?api_key=sekrit"), query: "desk", projectDir: sb.projectDir, project: "p")
        #expect(path.hasPrefix("assets/photo/") && path.hasSuffix(".png"))
        let asset = sb.projectDir.appendingPathComponent(path)
        #expect(try Data(contentsOf: asset) == Self.png)
        let text = try String(contentsOf: AssetSource.sidecarURL(for: asset), encoding: .utf8)
        #expect(!text.contains("sekrit"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let source = try decoder.decode(AssetSource.self, from: Data(text.utf8))
        #expect(source.service == "giphy" && source.query == "desk" && source.license == "CC0" && source.fetched != nil)
        #expect(try sb.entries().map(\.service) == ["giphy.download"])
    }

    @Test func braveDownloadIsLedgered() async throws {
        let sb = try SearchSandbox()
        _ = try await AssetDownloader(ledger: sb.ledger(), transport: FakeTransport(body: Self.png))
            .fetch(candidate("https://cdn.example.com/a.png", service: "brave"), query: nil, projectDir: sb.projectDir, project: "p")
        #expect(try sb.entries().map(\.service) == ["brave.download"])
    }

    @Test func exhaustedBudgetBlocksDownload() async throws {
        let sb = try SearchSandbox()
        try sb.ledger().record(UsageEntry(service: "brave.search", operation: "search", units: 1, unit: "query", estCostUSD: 1))
        let t = FakeTransport(body: Self.png)
        let downloader = AssetDownloader(ledger: try sb.ledger(budgets: ["brave": 0.5]), transport: t)
        await #expect(throws: SearchError.self) {
            _ = try await downloader.fetch(candidate("https://cdn.example.com/a.png", service: "brave"), query: nil, projectDir: sb.projectDir, project: nil)
        }
        #expect(t.requests.isEmpty)
    }

    @Test func mp4GoesToVideo() async throws {
        let sb = try SearchSandbox()
        let path = try await AssetDownloader(ledger: sb.ledger(), transport: FakeTransport(body: Self.mp4))
            .fetch(candidate("https://cdn.example.com/x.png"), query: nil, projectDir: sb.projectDir, project: nil)
        #expect(path.hasPrefix("assets/video/") && path.hasSuffix(".mp4"))
    }

    @Test(arguments: ["<!DOCTYPE html><html></html>", "<svg xmlns=\"http://www.w3.org/2000/svg\"/>", ""])
    func rejectsNonMedia(_ body: String) async throws {
        let sb = try SearchSandbox()
        let downloader = AssetDownloader(ledger: try sb.ledger(), transport: FakeTransport(body: Data(body.utf8)))
        await #expect(throws: SearchError.unsupportedType) {
            _ = try await downloader.fetch(candidate("https://cdn.example.com/a.png"), query: nil, projectDir: sb.projectDir, project: nil)
        }
        #expect(files(in: sb.projectDir).isEmpty)
    }

    @Test func rejectsOverCap() async throws {
        let sb = try SearchSandbox()
        let downloader = AssetDownloader(ledger: try sb.ledger(), transport: FakeTransport(body: Self.png), maxBytes: 32)
        await #expect(throws: SearchError.tooLarge(maxBytes: 32)) {
            _ = try await downloader.fetch(candidate("https://cdn.example.com/a.png"), query: nil, projectDir: sb.projectDir, project: nil)
        }
        #expect(files(in: sb.projectDir).isEmpty)
    }

    @Test(arguments: ["file:///etc/hosts", "ftp://example.com/a.png", "http://localhost/a.png", "http://127.0.0.1/a.png",
                      "http://[::1]/a.png", "https://user:pw@example.com/a.png", "not a url"])
    func rejectsUnsafeURLs(_ url: String) async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: Self.png)
        let downloader = AssetDownloader(ledger: try sb.ledger(), transport: t)
        await #expect(throws: SearchError.badURL) {
            _ = try await downloader.fetch(candidate(url), query: nil, projectDir: sb.projectDir, project: nil)
        }
        #expect(t.requests.isEmpty)
    }

    @Test func remoteNameCannotEscape() async throws {
        let sb = try SearchSandbox()
        let path = try await AssetDownloader(ledger: sb.ledger(), transport: FakeTransport(body: Self.png))
            .fetch(candidate("https://cdn.example.com/..%2F..%2F..%2Fevil.png"), query: nil, projectDir: sb.projectDir, project: nil)
        #expect(path.range(of: "^assets/photo/[0-9a-f]{8}\\.png$", options: .regularExpression) != nil)
    }

    @Test func symlinkedAssetsDirIsRefused() async throws {
        let sb = try SearchSandbox()
        let outside = sb.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside.appendingPathComponent("photo"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sb.projectDir.appendingPathComponent("assets"), withDestinationURL: outside)
        let downloader = AssetDownloader(ledger: try sb.ledger(), transport: FakeTransport(body: Self.png))
        await #expect(throws: SearchError.io("assets folder points outside the project")) {
            _ = try await downloader.fetch(candidate("https://cdn.example.com/a.png"), query: nil, projectDir: sb.projectDir, project: nil)
        }
        #expect(files(in: outside).isEmpty)
    }

    @Test func symlinkIsCheckedBeforeCreatingDirectories() async throws {
        let sb = try SearchSandbox()
        let outside = sb.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sb.projectDir.appendingPathComponent("assets"), withDestinationURL: outside)
        let downloader = AssetDownloader(ledger: try sb.ledger(), transport: FakeTransport(body: Self.png))
        await #expect(throws: SearchError.io("assets folder points outside the project")) {
            _ = try await downloader.fetch(candidate("https://cdn.example.com/a.png"), query: nil, projectDir: sb.projectDir, project: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("photo").path))
    }

    @Test func existingSidecarIsKept() async throws {
        let sb = try SearchSandbox()
        let downloader = AssetDownloader(ledger: try sb.ledger(), transport: FakeTransport(body: Self.png))
        let path = try await downloader.fetch(candidate("https://cdn.example.com/a.png"), query: "first", projectDir: sb.projectDir, project: nil)
        let sidecar = AssetSource.sidecarURL(for: sb.projectDir.appendingPathComponent(path))
        let before = try Data(contentsOf: sidecar)
        _ = try await downloader.fetch(candidate("https://cdn.example.com/a.png"), query: "second", projectDir: sb.projectDir, project: nil)
        #expect(try Data(contentsOf: sidecar) == before)
    }

    /// The same picture found again with a license used to keep the first, poorer note.
    @Test func aKnownLicenseReplacesAnUnknownOneButNotTheOtherWay() async throws {
        let sb = try SearchSandbox()
        let downloader = AssetDownloader(ledger: try sb.ledger(), transport: FakeTransport(body: Self.png))
        var poor = candidate("https://cdn.example.com/a.png", service: "brave")
        poor.license = "unknown (review before publishing)"
        var path = ""
        for (found, expected) in [(poor, "brave"), (candidate("https://cdn.example.com/a.png", service: "openverse"), "openverse"), (poor, "openverse")] {
            path = try await downloader.fetch(found, query: nil, projectDir: sb.projectDir, project: nil)
            #expect(AssetSource.load(for: sb.projectDir.appendingPathComponent(path))?.service == expected)
        }
        try Data("{".utf8).write(to: AssetSource.sidecarURL(for: sb.projectDir.appendingPathComponent(path)))
        _ = try await downloader.fetch(poor, query: nil, projectDir: sb.projectDir, project: nil)
        #expect(AssetSource.load(for: sb.projectDir.appendingPathComponent(path))?.service == "brave")
    }

    @Test func theSecureAddressIsAskedFirst() async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: Self.png)
        _ = try await AssetDownloader(ledger: sb.ledger(), transport: t)
            .fetch(candidate("http://cdn.example.com/a.png"), query: nil, projectDir: sb.projectDir, project: nil)
        #expect(t.requests.map { $0.url?.scheme } == ["https"])
        #expect(AssetDownloader.secured(try #require(URL(string: "http://cdn.example.com:8080/a.png"))) == nil)
    }

    @Test func aProjectFolderThatIsGoneIsNotMadeAgain() async throws {
        let sb = try SearchSandbox()
        let gone = sb.root.appendingPathComponent("renamed", isDirectory: true)
        let downloader = AssetDownloader(ledger: try sb.ledger(), transport: FakeTransport(body: Self.png))
        await #expect(throws: SearchError.self) {
            _ = try await downloader.fetch(candidate("https://cdn.example.com/a.png"), query: nil, projectDir: gone, project: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: gone.path))
    }
}
