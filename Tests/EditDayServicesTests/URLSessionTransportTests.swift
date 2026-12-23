import Foundation
import Testing
@testable import EditDayServices

/// Answers requests for `*.stub.example` inside the process; the network is never touched.
private final class StubProtocol: URLProtocol {
    static let chunk = Data(repeating: 7, count: 100_000)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let client, let url = request.url else { return }
        func respond(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) ?? HTTPURLResponse()
        }
        switch url.path {
        case "/declared":
            client.urlProtocol(self, didReceive: respond(200, ["Content-Length": "5000000"]), cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Self.chunk)
        case "/undeclared":
            client.urlProtocol(self, didReceive: respond(200), cacheStoragePolicy: .notAllowed)
            for _ in 0..<5 { client.urlProtocol(self, didLoad: Self.chunk) }
        case "/to-local", "/to-other", "/to-file":
            let target = ["/to-local": "http://127.0.0.1/secret", "/to-other": "https://other.stub.example/ok",
                          "/to-file": "file:///etc/hosts"][url.path] ?? ""
            guard let next = URL(string: target) else { return }
            client.urlProtocol(self, wasRedirectedTo: URLRequest(url: next), redirectResponse: respond(302, ["Location": target]))
        default:
            client.urlProtocol(self, didReceive: respond(200), cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data("ok".utf8))
        }
        client.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct URLSessionTransportTests {
    private func send(_ path: String, secret: Bool = false, maxBytes: Int = 250_000) async throws(SearchError) -> HTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        guard let url = URL(string: "https://cdn.stub.example\(path)") else { throw .badURL }
        var request = URLRequest(url: url, timeoutInterval: 60)
        if secret { request.setValue("token", forHTTPHeaderField: "X-Subscription-Token") }
        return try await URLSessionTransport(session: URLSession(configuration: configuration)).send(request, maxBytes: maxBytes)
    }

    @Test(arguments: ["/declared", "/undeclared"]) func stopsAtTheSizeLimit(path: String) async {
        await #expect(throws: SearchError.tooLarge(maxBytes: 250_000)) { try await send(path) }
    }

    @Test func aBodyAtTheLimitIsRead() async throws {
        #expect(try await send("/undeclared", maxBytes: 500_000).body.count == 500_000)
    }

    @Test(arguments: ["/to-local", "/to-file"]) func neverFollowsARedirectOffTheWeb(path: String) async throws {
        // The refused redirect is the answer itself, or an error. Never the target's content.
        guard let response = try? await send(path) else { return }
        #expect(response.status == 302 && response.body.isEmpty)
    }

    @Test func aRedirectKeepsSecretsOnTheirHost() async throws {
        #expect(try await send("/to-other").body == Data("ok".utf8))
        let kept = try? await send("/to-other", secret: true)
        #expect(kept?.body != Data("ok".utf8))
    }
}
