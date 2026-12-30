import EditDayCore
import Foundation
import Synchronization
import Testing
@testable import EditDayServices

@Suite struct SoundSearchTests {
    static let mp3 = Data([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3])
    static let signed = "https://files.lotsofsounds.com/a.mp3?Expires=1&Signature=SECRET"

    /// Answers by part of the address.
    final class Web: HTTPTransport {
        let answers: [(String, Data)]
        private let seen = Mutex<[URLRequest]>([])
        var asked: [URLRequest] { seen.withLock { $0 } }
        init(_ answers: [(String, Data)]) { self.answers = answers }
        func send(_ request: URLRequest, maxBytes: Int) async throws(SearchError) -> HTTPResponse {
            seen.withLock { $0.append(request) }
            let url = request.url?.absoluteString ?? ""
            guard let body = answers.first(where: { url.contains($0.0) })?.1 else { return HTTPResponse(status: 404, body: Data()) }
            return HTTPResponse(status: 200, body: body)
        }
    }

    private static let stream = Data(#"{"data":{"id":"fs-119153","name":"x","stream_url":"\#(signed)"}}"#.utf8)

    @Test func lotsOfSoundsNeedsNoKeyAndLeavesOutUnsafeIds() async throws {
        let sb = try SearchSandbox(), t = FakeTransport(body: try searchFixture("lotsofsounds-sample"))
        let found = try await LotsOfSoundsClient(ledger: sb.ledger(), project: "p", transport: t).search("marker", limit: 30)
        #expect(found.map(\.id) == ["fs-119153", "fs-124758"])
        #expect(found[0].title == "Squeaking Marker" && found[0].license == "CC0 1.0" && found[0].pageURL == "https://freesound.org/s/119153/" && found[0].url == nil)
        #expect(t.requests.first?.url?.absoluteString == "https://api.lotsofsounds.com/api/v1/sounds/sample?q=marker&limit=12")
        #expect(try sb.entries().map { "\($0.service) \($0.estCostUSD)" } == ["lotsofsounds.search 0.0"])
    }

    @Test func openverseGivesOnlyCC0() async throws {
        let sb = try SearchSandbox(), t = FakeTransport(body: try searchFixture("openverse-audio"))
        let found = try await OpenverseSoundClient(ledger: sb.ledger(), project: nil, transport: t).search("whoosh", limit: 5)
        #expect(found.map(\.title) == ["Deep Whoosh #1"] && found[0].seconds == 3.155)
        #expect(t.requests.first?.url?.query()?.contains("license=cc0") == true)
    }

    @Test func aSoundIsKeptOnceWithoutItsSignature() async throws {
        let sb = try SearchSandbox(), web = Web([("/stream", Self.stream), ("files.lotsofsounds.com", Self.mp3)])
        let client = LotsOfSoundsClient(ledger: try sb.ledger(), project: nil, transport: web)
        let files = SoundFiles(folder: sb.root.appendingPathComponent("sfx"))
        let sound = SoundCandidate(id: "fs-119153", service: "lotsofsounds", title: "../Squeaking: Marker/", seconds: 3, pageURL: "https://freesound.org/s/119153/", license: "CC0 1.0")
        let url = try await files.keep(sound, query: "marker", client: client, transport: web)
        #expect(url.lastPathComponent == "Squeaking Marker (fs-119153).mp3" && url.deletingLastPathComponent().lastPathComponent == "sfx")
        #expect(try await files.keep(sound, query: "marker", client: client, transport: web).lastPathComponent == url.lastPathComponent)
        #expect(web.asked.count == 2, "the second time asks nobody")
        let note = try String(contentsOf: AssetSource.sidecarURL(for: url), encoding: .utf8)
        #expect(note.contains("CC0 1.0") && note.contains("freesound.org") && !note.contains("SECRET"))
        // Found by the words it was searched with, too.
        #expect(files.search("marker").count == 1 && files.search("squeaking").count == 1 && files.search("whoosh").isEmpty)
    }

    @Test func whatIsNoSoundIsNotKept() async throws {
        let sb = try SearchSandbox(), web = Web([("/stream", Self.stream), ("files.lotsofsounds.com", Data("<html>not a sound at all</html>".utf8))])
        let client = LotsOfSoundsClient(ledger: try sb.ledger(), project: nil, transport: web)
        let folder = sb.root.appendingPathComponent("sfx")
        await #expect(throws: SearchError.notSound) {
            _ = try await SoundFiles(folder: folder).keep(SoundCandidate(id: "fs-1", service: "lotsofsounds", title: "x", seconds: 1, license: "CC0 1.0"),
                                                          query: "x", client: client, transport: web)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
