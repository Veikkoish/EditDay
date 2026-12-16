import EditDayCore
import Foundation
import Testing
@testable import EditDayServices

@Suite struct SearchClientTests {
    static let key = "test-secret-key-123"

    enum Metered: String, CaseIterable {
        case brave, giphy
        var fixture: String { self == .brave ? "brave-images" : "giphy-search" }
        var keyName: String { self == .brave ? "BRAVE_API_KEY" : "GIPHY_API_KEY" }

        func client(_ sb: SearchSandbox, _ t: FakeTransport, key: String?, budgets: [String: Double] = [:]) throws -> any MediaSearchClient {
            let secrets = sb.secrets(key.map { [keyName: $0] } ?? [:])
            let ledger = try sb.ledger(budgets: budgets)
            return self == .brave
                ? BraveSearchClient(secrets: secrets, ledger: ledger, project: "p", transport: t)
                : GiphySearchClient(secrets: secrets, ledger: ledger, project: "p", transport: t)
        }
    }

    @Test(arguments: Metered.allCases) func successRecordsOneLedgerEntry(_ m: Metered) async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: try searchFixture(m.fixture))
        let found = try await m.client(sb, t, key: Self.key).search("desk", limit: 5)
        #expect(found.count == 1)
        #expect(t.requests.count == 1)
        let entries = try sb.entries()
        #expect(entries.map(\.service) == ["\(m.rawValue).search"])
        #expect(entries.first?.estCostUSD == (m == .brave ? 0.005 : 0))
        #expect(entries.first?.project == "p")
    }

    @Test(arguments: Metered.allCases) func budgetBlocksBeforeAnyRequest(_ m: Metered) async throws {
        let sb = try SearchSandbox()
        let ledger = try sb.ledger()
        try ledger.record(UsageEntry(service: "\(m.rawValue).search", operation: "search", units: 1, unit: "query", estCostUSD: 1))
        let t = FakeTransport(body: try searchFixture(m.fixture))
        let client = try m.client(sb, t, key: Self.key, budgets: [m.rawValue: 0.5])
        await #expect {
            _ = try await client.search("desk", limit: 5)
        } throws: {
            guard case .ledger(.budgetExceeded) = $0 as? SearchError else { return false }
            return true
        }
        #expect(t.requests.isEmpty)
        #expect(try sb.entries().count == 1)
    }

    @Test(arguments: Metered.allCases) func missingKeyMakesNoCall(_ m: Metered) async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: try searchFixture(m.fixture))
        let client = try m.client(sb, t, key: nil)
        await #expect(throws: SearchError.missingKey(m.keyName)) { _ = try await client.search("desk", limit: 5) }
        #expect(t.requests.isEmpty)
        #expect(try sb.entries().isEmpty)
    }

    @Test(arguments: Metered.allCases) func failedRequestRecordsNothing(_ m: Metered) async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(status: 401, body: Data("bad key \(Self.key)".utf8))
        do {
            _ = try await m.client(sb, t, key: Self.key).search("desk", limit: 5)
            Issue.record("expected an error")
        } catch let error as SearchError {
            #expect(error == .http(service: m.rawValue, status: 401))
            #expect(!error.message.contains(Self.key))
        }
        #expect(try sb.entries().isEmpty)
    }

    @Test(arguments: Metered.allCases) func unparseable2xxIsStillRecorded(_ m: Metered) async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: Data("<html>".utf8))
        let client = try m.client(sb, t, key: Self.key)
        await #expect(throws: SearchError.decode(service: m.rawValue)) { _ = try await client.search("desk", limit: 5) }
        #expect(try sb.entries().count == 1)
    }

    @Test func braveKeyIsAHeaderOnly() async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: try searchFixture("brave-images"))
        let found = try await Metered.brave.client(sb, t, key: Self.key).search("desk", limit: 5)
        let request = try #require(t.requests.first)
        #expect(request.value(forHTTPHeaderField: "X-Subscription-Token") == Self.key)
        #expect(request.url?.absoluteString.contains(Self.key) == false)
        #expect(found.first?.url == "https://img.example.com/desk.jpg")
        #expect(found.first?.width == 1200)
    }

    @Test func giphyReturnsMP4WithoutTheKey() async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: try searchFixture("giphy-search"))
        let found = try await Metered.giphy.client(sb, t, key: Self.key).search("cat", limit: 5)
        #expect(found.first?.mediaType == .video)
        #expect(found.first?.url == "https://media.giphy.example.com/g1.mp4")
        let json = String(decoding: try JSONEncoder().encode(found), as: UTF8.self)
        #expect(!json.contains(Self.key))
        let usage = try String(contentsOf: sb.paths.usageFile, encoding: .utf8)
        #expect(!usage.contains(Self.key))
    }

    /// URLError carries the failing URL (with GIPHY's api_key); the transport must reduce it to a code.
    @Test func transportErrorsDropTheURL() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FailingURLProtocol.self]
        let transport = URLSessionTransport(session: URLSession(configuration: config))
        let url = try #require(URL(string: "https://api.giphy.example.com/?api_key=\(Self.key)"))
        do throws(SearchError) {
            _ = try await transport.send(URLRequest(url: url), maxBytes: 100)
            Issue.record("expected an error")
        } catch {
            #expect(error == .transport("network error \(URLError.Code.cannotConnectToHost.rawValue)"))
            #expect(!error.message.contains(Self.key) && !"\(error)".contains(Self.key))
        }
    }

    @Test func openverseParsesAndRecordsFree() async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: try searchFixture("openverse-images"))
        let found = try await OpenverseSearchClient(ledger: sb.ledger(), project: nil, transport: t).search("harbor", limit: 5)
        #expect(found.map(\.id) == ["abc"])
        #expect(found.first?.license == "BY 2.0")
        #expect(try sb.entries().map { "\($0.service) \($0.estCostUSD)" } == ["openverse.search 0.0"])
    }

    @Test func wikipediaParsesInRankOrderAndRecordsFree() async throws {
        let sb = try SearchSandbox()
        let t = FakeTransport(body: try searchFixture("wikipedia-commons"))
        let found = try await WikipediaSearchClient(ledger: sb.ledger(), project: nil, transport: t).search("x", limit: 5)
        #expect(found.map(\.title) == ["First.jpg", "Second.png"])
        #expect(found.first?.url == "https://upload.example.org/1920px-first.jpg")
        #expect(found.first?.attribution == "Ada")
        #expect(found.first?.license == "CC BY-SA 4.0")
        #expect(try sb.entries().map { "\($0.service) \($0.estCostUSD)" } == ["wikipedia.search 0.0"])
    }
}

/// Fails every request locally with an error that contains the full request URL.
final class FailingURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url?.absoluteString ?? ""
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost, userInfo: [
            NSURLErrorFailingURLErrorKey: request.url as Any, NSLocalizedDescriptionKey: "cannot reach \(url)",
        ]))
    }
    override func stopLoading() {}
}
