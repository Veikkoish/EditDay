import EditDayCore
import Foundation
import Network
import Synchronization
import Testing
@testable import EditDayServices

/// Answers requests in order and records them. Never touches the network.
final class ScriptedGoogleTransport: GoogleTransport {
    private struct State {
        var queue: [Result<GoogleResponse, YouTubeError>]
        var requests: [URLRequest] = []
    }
    private let state: Mutex<State>

    init(_ replies: [Result<GoogleResponse, YouTubeError>]) { state = Mutex(State(queue: replies)) }

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var remaining: Int { state.withLock { $0.queue.count } }

    func send(_ request: URLRequest, maxBytes: Int) async throws(YouTubeError) -> GoogleResponse {
        let next = state.withLock { s -> Result<GoogleResponse, YouTubeError>? in
            s.requests.append(request)
            return s.queue.isEmpty ? nil : s.queue.removeFirst()
        }
        guard let next else { throw .badResponse("unscripted request") }
        return try next.get()
    }

    func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(YouTubeError) -> GoogleResponse {
        var request = request
        do {
            try file.seek(toOffset: UInt64(offset))
            request.httpBody = try file.read(upToCount: length)
        } catch { throw .io("read") }
        return try await send(request, maxBytes: .max)
    }
}

final class ForceCounter: Sendable {
    let count = Mutex(0)
}

private func ok(_ status: Int, _ headers: [String: String] = [:], _ body: String = "") -> Result<GoogleResponse, YouTubeError> {
    .success(GoogleResponse(status: status, headers: headers, body: Data(body.utf8)))
}

@Suite struct YouTubeServiceTests {
    let config = GoogleClientConfig(clientID: "cid", clientSecret: "csecret")
    let uri = YouTubeSessionURI("https://www.googleapis.com/upload/fake-session")!

    private func client(_ transport: ScriptedGoogleTransport, forced: ForceCounter? = nil) -> YouTubeClient {
        YouTubeClient(transport: transport, chunkSize: 4, sleep: { _ in }) { force in
            if force { forced?.count.withLock { $0 += 1 }; return "fresh" }
            return "stale"
        }
    }

    private func file(_ sb: SearchSandbox, _ text: String = "0123456789") throws -> FileHandle {
        let url = sb.root.appendingPathComponent("video.mp4")
        try Data(text.utf8).write(to: url)
        return try FileHandle(forReadingFrom: url)
    }

    @Test func pkceMatchesRFC7636() throws {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let a = try PKCE.make(), b = try PKCE.make()
        #expect(a.verifier.count == 64)
        #expect(a.verifier != b.verifier && a.state != b.state)
    }

    @Test func authorizationURLParameters() throws {
        let pkce = try PKCE.make()
        let url = try GoogleOAuth(config: config, transport: ScriptedGoogleTransport([]))
            .authorizationURL(pkce: pkce, redirectURI: "http://127.0.0.1:1234/")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["code_challenge"] == pkce.challenge && items["code_challenge_method"] == "S256")
        #expect(items["access_type"] == "offline" && items["prompt"] == "consent" && items["state"] == pkce.state)
        #expect(items["redirect_uri"] == "http://127.0.0.1:1234/" && items["client_id"] == "cid")
        #expect(items["scope"] == GoogleOAuth.scopes.joined(separator: " "))
        #expect(!url.absoluteString.contains(pkce.verifier) && !url.absoluteString.contains("csecret"))
    }

    private func get(_ uri: String) async throws -> Int {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(from: try #require(URL(string: uri)))
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    @Test func loopbackReceivesCodeAfterFavicon() async throws {
        let receiver = try LoopbackReceiver(state: "abc")
        #expect(receiver.boundHost == NWEndpoint.hostPort(host: "127.0.0.1", port: .any))
        try await receiver.start()
        let base = receiver.redirectURI
        #expect(base.hasPrefix("http://127.0.0.1:"))
        let waiting = Task { try await receiver.waitForCode(timeout: .seconds(10)) }
        #expect(try await get(base + "favicon.ico") == 404)
        #expect(try await get(base) == 404)
        #expect(try await get(base + "?code=xyz&state=abc") == 200)
        #expect(try await waiting.value == "xyz")
    }

    @Test func loopbackRejectsWrongState() async throws {
        let receiver = try LoopbackReceiver(state: "abc")
        try await receiver.start()
        let uri = receiver.redirectURI
        let waiting = Task { try await receiver.waitForCode(timeout: .seconds(10)) }
        #expect(try await get(uri + "?code=evil&state=nope") == 400)
        #expect(try await get(uri + "?error=access_denied") == 400)
        #expect(try await get(uri + "?code=xyz&state=abc") == 200)
        #expect(try await waiting.value == "xyz")
    }

    @Test func loopbackStartFailsOnWaitingAndCancellation() async throws {
        #expect(LoopbackReceiver.startOutcome(.waiting(.posix(.EADDRINUSE))) == false)
        #expect(LoopbackReceiver.startOutcome(.setup) == nil)
        #expect(LoopbackReceiver.startOutcome(.ready) == true)
        let receiver = try LoopbackReceiver(state: "abc")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await receiver.start()
        }
        let result = await task.result
        #expect(throws: YouTubeError.cancelled) { try result.get() }
    }

    @Test func loopbackAccessDenied() async throws {
        let receiver = try LoopbackReceiver(state: "abc")
        try await receiver.start()
        let uri = receiver.redirectURI
        async let status = get(uri + "?error=access_denied&state=abc")
        await #expect(throws: YouTubeError.reconnectRequired) { try await receiver.waitForCode(timeout: .seconds(10)) }
        _ = try? await status
    }

    @Test func loopbackTimesOut() async throws {
        let receiver = try LoopbackReceiver(state: "abc")
        try await receiver.start()
        await #expect(throws: YouTubeError.timedOut) { try await receiver.waitForCode(timeout: .milliseconds(150)) }
    }

    @Test func loopbackHonorsCancellation() async throws {
        let receiver = try LoopbackReceiver(state: "abc")
        try await receiver.start()
        let task = Task { try await receiver.waitForCode(timeout: .seconds(30)) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.result
        #expect(throws: YouTubeError.cancelled) { try result.get() }
    }

    @Test func exchangeFormBody() async throws {
        let t = ScriptedGoogleTransport([ok(200, [:], #"{"access_token":"a1","refresh_token":"r1","expires_in":3600}"#)])
        let token = try await GoogleOAuth(config: config, transport: t).exchange(code: "c/1", verifier: "ver", redirectURI: "http://127.0.0.1:9/")
        #expect(token.accessToken == "a1" && token.refreshToken == "r1")
        let request = try #require(t.requests.first)
        #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/token")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("grant_type=authorization_code") && body.contains("code=c%2F1") && body.contains("code_verifier=ver"))
    }

    @Test func missingRefreshTokenMeansReconnect() async {
        let t = ScriptedGoogleTransport([ok(200, [:], #"{"access_token":"a1"}"#)])
        await #expect(throws: YouTubeError.reconnectRequired) {
            try await GoogleOAuth(config: config, transport: t).exchange(code: "c", verifier: "v", redirectURI: "u")
        }
    }

    @Test func refreshKeepsOldRefreshTokenAndSaves() async throws {
        let sb = try SearchSandbox()
        let store = TokenStore(paths: sb.paths)
        try store.save(YouTubeToken(refreshToken: "r0", accessToken: "a0", expiresAt: Date().addingTimeInterval(30), scopes: []))
        let t = ScriptedGoogleTransport([ok(200, [:], #"{"access_token":"a2","expires_in":3600}"#)])
        let oauth = GoogleOAuth(config: config, transport: t)
        #expect(try await oauth.validAccessToken(store: store) == "a2")
        #expect(store.load()?.refreshToken == "r0")
        let body = String(decoding: t.requests.first?.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("grant_type=refresh_token") && body.contains("refresh_token=r0"))
        // Fresh enough now: no further request.
        #expect(try await oauth.validAccessToken(store: store) == "a2")
        #expect(t.requests.count == 1)
    }

    @Test func invalidGrantMeansReconnect() async {
        let t = ScriptedGoogleTransport([ok(400, [:], #"{"error":"invalid_grant"}"#)])
        let token = YouTubeToken(refreshToken: "r", accessToken: "a", expiresAt: .distantPast, scopes: [])
        await #expect(throws: YouTubeError.reconnectRequired) { try await GoogleOAuth(config: config, transport: t).refresh(token) }
        #expect(YouTubeError.reconnectRequired.message.contains("7 days"))
    }

    @Test func revokeUsesFormBody() async throws {
        let t = ScriptedGoogleTransport([ok(200)])
        try await GoogleOAuth(config: config, transport: t).revoke(YouTubeToken(refreshToken: "rr", accessToken: "a", expiresAt: Date(), scopes: []))
        let request = try #require(t.requests.first)
        #expect(request.httpMethod == "POST" && request.url?.absoluteString == "https://oauth2.googleapis.com/revoke")
        #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self) == "token=rr")
    }

    @Test func tokenFileIs0600() throws {
        let sb = try SearchSandbox()
        let store = TokenStore(paths: sb.paths)
        try store.save(YouTubeToken(refreshToken: "r", accessToken: "a", expiresAt: Date(), scopes: []))
        let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let dirMode = try FileManager.default.attributesOfItem(atPath: sb.paths.secretsDir.path)[.posixPermissions] as? Int
        #expect(dirMode == 0o700)
        try store.delete()
        #expect(store.load() == nil)
    }

    @Test func tokenStoreFollowsSecretsSymlink() throws {
        let sb = try SearchSandbox()
        let real = sb.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sb.paths.home, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: sb.paths.home.appendingPathComponent("secrets").path, withDestinationPath: real.path)
        try TokenStore(paths: sb.paths).save(YouTubeToken(refreshToken: "r", accessToken: "a", expiresAt: Date(), scopes: []))
        #expect(FileManager.default.fileExists(atPath: real.appendingPathComponent("youtube-token.json").path))
    }

    private func writeClient(_ sb: SearchSandbox, _ name: String, _ kind: String = "installed") throws {
        try FileManager.default.createDirectory(at: sb.paths.secretsDir, withIntermediateDirectories: true)
        try Data(#"{"\#(kind)":{"client_id":"id1","client_secret":"s1"}}"#.utf8)
            .write(to: sb.paths.secretsDir.appendingPathComponent(name))
    }

    private func loadMessage(_ sb: SearchSandbox, _ env: [String: String] = [:]) -> String {
        do {
            _ = try GoogleClientConfig.load(paths: sb.paths, secrets: sb.secrets(env))
            return "ok"
        } catch { return error.message }
    }

    @Test func clientConfigCases() throws {
        let sb = try SearchSandbox()
        #expect(loadMessage(sb).contains(sb.paths.secretsDir.path))
        try writeClient(sb, "client_secret_a.json")
        #expect(loadMessage(sb) == "ok")
        try writeClient(sb, "client_secret_b.json")
        #expect(loadMessage(sb).contains("keep one or set YOUTUBE_CLIENT_SECRET_FILE"))
        #expect(loadMessage(sb, ["YOUTUBE_CLIENT_SECRET_FILE": "secrets/client_secret_b.json"]) == "ok")
    }

    @Test func webClientIsRefused() throws {
        let sb = try SearchSandbox()
        try writeClient(sb, "client_secret.json", "web")
        #expect(loadMessage(sb).contains("Create a Desktop app OAuth client"))
    }

    @Test func startThenResumeThenDone() async throws {
        let sb = try SearchSandbox()
        let t = ScriptedGoogleTransport([
            ok(200, ["location": "https://www.googleapis.com/upload/fake-session"]),
            ok(308, ["range": "bytes=0-3"]),
            ok(308, ["range": "bytes=0-5"]),  // the server kept only part of the second chunk
            ok(201, [:], #"{"id":"vid123","status":{"privacyStatus":"private"}}"#),
        ])
        let c = client(t)
        let session = try await c.startUpload(YouTubeVideoMetadata(title: "T", description: "D", privacy: "unlisted"), fileSize: 10)
        let video = try await c.uploadChunks(session, file: try file(sb), fileSize: 10, from: 0) { _ in }
        #expect(video == YouTubeUploadedVideo(id: "vid123", privacy: "private"))
        let r = t.requests
        #expect(r[0].value(forHTTPHeaderField: "X-Upload-Content-Length") == "10")
        #expect(r[0].value(forHTTPHeaderField: "X-Upload-Content-Type") == "video/mp4")
        let body = String(decoding: r[0].httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains(#""selfDeclaredMadeForKids":false"#) && body.contains(#""privacyStatus":"unlisted""#))
        #expect(r.dropFirst().map { $0.value(forHTTPHeaderField: "Content-Range") } == ["bytes 0-3/10", "bytes 4-7/10", "bytes 6-9/10"])
        #expect(r.last?.httpBody == Data("6789".utf8))
    }

    @Test func refreshesOn401MidUpload() async throws {
        let sb = try SearchSandbox()
        let t = ScriptedGoogleTransport([ok(308, ["range": "bytes=0-3"]), ok(401), ok(308, ["range": "bytes=0-7"]), ok(200, [:], #"{"id":"v"}"#)])
        let forced = ForceCounter()
        _ = try await client(t, forced: forced).uploadChunks(uri, file: try file(sb), fileSize: 10, from: 0) { _ in }
        #expect(forced.count.withLock { $0 } == 1)
        #expect(t.requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer fresh")
        #expect(t.requests[1].value(forHTTPHeaderField: "Content-Range") == t.requests[2].value(forHTTPHeaderField: "Content-Range"))
    }

    @Test func serverErrorQueriesThenResumes() async throws {
        let sb = try SearchSandbox()
        let t = ScriptedGoogleTransport([ok(503), .failure(.network(-1005)), ok(308, ["range": "bytes=0-7"]), ok(200, [:], #"{"id":"v"}"#)])
        _ = try await client(t).uploadChunks(uri, file: try file(sb), fileSize: 10, from: 0) { _ in }
        #expect(t.requests.map { $0.value(forHTTPHeaderField: "Content-Range") } == ["bytes 0-3/10", "bytes */10", "bytes */10", "bytes 8-9/10"])
    }

    @Test func givesUpAfterBackoff() async throws {
        let sb = try SearchSandbox()
        let t = ScriptedGoogleTransport(Array(repeating: ok(500), count: 6))
        let handle = try file(sb)
        await #expect(throws: YouTubeError.http(status: 500)) {
            try await client(t).uploadChunks(uri, file: handle, fileSize: 10, from: 0) { _ in }
        }
        #expect(t.remaining == 0)
    }

    @Test func queryOutcomes() async throws {
        let t = ScriptedGoogleTransport([ok(200, [:], #"{"id":"v9"}"#), ok(404), ok(410), ok(308)])
        let c = client(t)
        #expect(try await c.queryUpload(uri, fileSize: 10) == .done(YouTubeUploadedVideo(id: "v9", privacy: nil)))
        #expect(try await c.queryUpload(uri, fileSize: 10) == .expired)
        #expect(try await c.queryUpload(uri, fileSize: 10) == .expired)
        #expect(try await c.queryUpload(uri, fileSize: 10) == .incomplete(next: 0))
    }

    @Test(arguments: [("quotaExceeded", YouTubeError.quotaExceeded), ("uploadLimitExceeded", .uploadLimitExceeded)])
    func quotaReasons(reason: String, expected: YouTubeError) async {
        let t = ScriptedGoogleTransport([ok(403, [:], #"{"error":{"errors":[{"reason":"\#(reason)"}]}}"#)])
        await #expect(throws: expected) {
            try await client(t).startUpload(YouTubeVideoMetadata(title: "T", description: "", privacy: "private"), fileSize: 1)
        }
    }

    @Test func channel() async throws {
        let t = ScriptedGoogleTransport([ok(200, [:], #"{"items":[{"id":"UC1","snippet":{"title":"Friday"}}]}"#)])
        #expect(try await client(t).channel() == YouTubeChannel(id: "UC1", title: "Friday"))
    }

    @Test func redirectGuardTreatsAuthorizationAsSecret() throws {
        var original = URLRequest(url: try #require(URL(string: "https://api.example.com/x")))
        let cross = URLRequest(url: try #require(URL(string: "https://evil.example.net/x")))
        #expect(RedirectGuard.allows(original: original, redirect: cross))
        original.setValue("Bearer x", forHTTPHeaderField: "Authorization")
        #expect(!RedirectGuard.allows(original: original, redirect: cross))
        #expect(RedirectGuard.allows(original: original, redirect: URLRequest(url: try #require(URL(string: "https://api.example.com/y")))))
    }

    @Test func redirectWithSecretNeedsHTTPSAndIgnoresHostCase() throws {
        func request(_ url: String) throws -> URLRequest { URLRequest(url: try #require(URL(string: url))) }
        var original = try request("https://API.example.com/x")
        original.setValue("Bearer x", forHTTPHeaderField: "Authorization")
        #expect(RedirectGuard.allows(original: original, redirect: try request("https://api.EXAMPLE.com/y")))
        #expect(!RedirectGuard.allows(original: original, redirect: try request("http://api.example.com/y")))
    }

    @Test func secretsNeverAppearInErrorsOrDescriptions() async throws {
        let sb = try SearchSandbox()
        let sentinels = ["SENTINEL-ACCESS", "SENTINEL-REFRESH", "SENTINEL-CODE", "SENTINEL-SESSION", "SENTINEL-VERIFIER"]
        let body = #"{"error":"\#(sentinels.joined(separator: " "))"}"#
        var printed: [String] = []
        func record(_ error: YouTubeError) {
            printed += [error.message, String(describing: error), String(reflecting: error)]
        }
        let oauth = GoogleOAuth(config: config, transport: ScriptedGoogleTransport([ok(500, [:], body), ok(400, [:], body), ok(403, [:], body)]))
        let token = YouTubeToken(refreshToken: "SENTINEL-REFRESH", accessToken: "SENTINEL-ACCESS", expiresAt: Date(), scopes: [])
        do { _ = try await oauth.exchange(code: "SENTINEL-CODE", verifier: "SENTINEL-VERIFIER", redirectURI: "u") } catch { record(error) }
        do { _ = try await oauth.refresh(token) } catch { record(error) }
        do { try await oauth.revoke(token) } catch { record(error) }
        let session = try #require(YouTubeSessionURI("https://www.googleapis.com/upload?upload_id=SENTINEL-SESSION"))
        let t = ScriptedGoogleTransport([ok(400, ["location": "SENTINEL-SESSION"], body), ok(200, ["location": "http://SENTINEL-SESSION"])])
        let handle = try file(sb)
        do { _ = try await client(t).uploadChunks(session, file: handle, fileSize: 10, from: 0) { _ in } } catch { record(error) }
        do { _ = try await client(t).startUpload(YouTubeVideoMetadata(title: "T", description: "", privacy: "private"), fileSize: 1) } catch { record(error) }
        printed += [String(describing: token), String(reflecting: token), String(describing: session), String(reflecting: session)]
        var dumped = ""
        dump(token, to: &dumped); dump(session, to: &dumped)
        printed.append(dumped)
        #expect(printed.count > 15)
        for sentinel in sentinels {
            for text in printed { #expect(!text.contains(sentinel)) }
        }
    }
}
