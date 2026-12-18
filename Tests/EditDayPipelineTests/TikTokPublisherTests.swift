import EditDayCore
@testable import EditDayServices
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

private let uploadURL = "https://open-upload.example.test/video/?upload_token=SENTINEL-UPLOAD-URL"
private func initOK(_ id: String = "pub1") -> Result<SocialResponse, SocialError> {
    socialReply(200, #"{"data":{"publish_id":"\#(id)","upload_url":"\#(uploadURL)"},"error":{"code":"ok"}}"#)
}
private func status(_ value: String, bytes: Int64 = 0) -> Result<SocialResponse, SocialError> {
    socialReply(200, #"{"data":{"status":"\#(value)","uploaded_bytes":\#(bytes)},"error":{"code":"ok"}}"#)
}
private let inbox = status("SEND_TO_USER_INBOX")

private final class Notices: Sendable {
    let lines = Mutex<[String]>([])
}

private func connect(_ sb: SocialSandbox, expiresIn: TimeInterval = 7200) throws {
    try TikTokToken.store(paths: sb.paths).save(TikTokToken(
        access: "SENTINEL-TT-ACCESS", expiry: Date().addingTimeInterval(expiresIn), refresh: "SENTINEL-TT-REFRESH",
        refreshExpiry: Date().addingTimeInterval(100 * 86_400), openId: "o1", displayName: "Friday",
        scopes: TikTokOAuth.scopes))
}

private func publisher(_ sb: SocialSandbox, _ t: ScriptedSocialTransport) -> TikTokPublisher {
    TikTokPublisher(paths: sb.paths, secrets: sb.secrets, transport: t, sleep: { _ in }, loopbackTimeout: .milliseconds(300))
}

private func sendDraft(_ sb: SocialSandbox, _ t: ScriptedSocialTransport, again: Bool = false,
                  notices: Notices? = nil) async -> (TikTokUploadResult?, PublishError?) {
    let collected = Mutex<[String]>([])
    do throws(PipelineError) {
        let result = try await publisher(sb, t).upload(projectDir: sb.dir, caption: "my caption", again: again) { event in
            if case .notice(let text) = event { collected.withLock { $0.append(text) } }
        }
        let seen = collected.withLock { $0 }
        notices?.lines.withLock { $0 = seen }
        return (result, nil)
    } catch {
        let seen = collected.withLock { $0 }
        notices?.lines.withLock { $0 = seen }
        if case .publish(let failure) = error { return (nil, failure) }
        return (nil, nil)
    }
}

/// Answers a refresh after a delay that would throw if the caller's cancellation reached it.
private final class SlowRefreshTransport: SocialTransport {
    let started = Mutex(false)

    func send(_ request: URLRequest, maxBytes: Int) async throws(SocialError) -> SocialResponse {
        started.withLock { $0 = true }
        do { try await Task.sleep(for: .milliseconds(400)) } catch { throw .cancelled }
        return SocialResponse(status: 200, body: Data(#"{"access_token":"a2","expires_in":7200,"refresh_token":"r2"}"#.utf8))
    }

    func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(SocialError) -> SocialResponse {
        throw .invalid("unused")
    }

    func uploadStream(_ request: URLRequest, file: FileHandle, offset: Int64, length: Int64,
                      progress: @escaping @Sendable (Int64) -> Void) async throws(SocialError) -> SocialResponse {
        throw .invalid("unused")
    }
}

@Suite struct TikTokOAuthTests {
    @Test(.timeLimit(.minutes(1))) func cancellingTheCallerDoesNotLoseTheRotatedToken() async throws {
        let sb = try SocialSandbox()
        try connect(sb, expiresIn: 60)
        let t = SlowRefreshTransport()
        let client = try TikTokOAuth(keys: PublishKeys(paths: sb.paths, secrets: sb.secrets), transport: t)
        let store = TikTokToken.store(paths: sb.paths), lockFile = TikTokToken.lockFile(paths: sb.paths)
        let task = Task { try? await client.validAccessToken(store: store, lockFile: lockFile) }
        while !t.started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        _ = await task.value
        #expect(store.load()?.refresh == "r2")
    }

    @Test func aFailedSaveIsRetriedOnce() throws {
        var calls = 0
        try TikTokOAuth.retryingOnce { () throws(SocialError) in
            calls += 1
            if calls == 1 { throw .io("disk") }
        }
        #expect(calls == 2)
        calls = 0
        #expect(throws: SocialError.io("disk")) {
            try TikTokOAuth.retryingOnce { () throws(SocialError) in
                calls += 1
                throw .io("disk")
            }
        }
        #expect(calls == 2)
    }

    private func oauth(_ sb: SocialSandbox, _ t: ScriptedSocialTransport) throws -> TikTokOAuth {
        try TikTokOAuth(keys: PublishKeys(paths: sb.paths, secrets: sb.secrets), transport: t)
    }

    @Test func hexChallenge() {
        #expect(TikTokPKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
            == "13d31e961a1ad8ec2f16b10c4c982e0876a878ad6df144566ee1894acb70f9c3")
    }

    @Test func authorizationURL() throws {
        let sb = try SocialSandbox()
        let url = try oauth(sb, .init()).authorizationURL(
            verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "s", redirectURI: "http://127.0.0.1:5555/callback/")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["scope"] == "user.info.basic,video.upload" && items["client_key"] == "key1")
        #expect(items["code_challenge"] == "13d31e961a1ad8ec2f16b10c4c982e0876a878ad6df144566ee1894acb70f9c3")
        #expect(items["code_challenge_method"] == "S256" && items["redirect_uri"] == "http://127.0.0.1:5555/callback/")
        #expect(!url.absoluteString.contains("dBjftJ"))
    }

    @Test func signInSendsVerifierAndSplitsCommaScopes() async throws {
        let sb = try SocialSandbox()
        let t = ScriptedSocialTransport([
            socialReply(200, #"{"access_token":"a1","expires_in":7200,"refresh_token":"r1","refresh_expires_in":1000,"open_id":"o1","scope":"user.info.basic,video.upload"}"#),
            socialReply(200, #"{"data":{"user":{"display_name":"Friday"}},"error":{"code":"ok"}}"#),
        ])
        let token = try await oauth(sb, t).signIn(code: "c1", verifier: "v1", redirectURI: "http://127.0.0.1:5555/callback/")
        #expect(token.scopes == ["user.info.basic", "video.upload"] && token.displayName == "Friday")
        let form = t.requests[0].form
        #expect(form.contains("code_verifier=v1") && form.contains("client_key=key1") && form.contains("grant_type=authorization_code"))
    }

    @Test func refreshRotationSavesTheNewToken() async throws {
        let sb = try SocialSandbox()
        try connect(sb, expiresIn: 60)
        let t = ScriptedSocialTransport([socialReply(200, #"{"access_token":"a2","expires_in":7200,"refresh_token":"r2"}"#)])
        let store = TikTokToken.store(paths: sb.paths)
        let access = try await oauth(sb, t).validAccessToken(store: store, lockFile: TikTokToken.lockFile(paths: sb.paths))
        #expect(access == "a2" && store.load()?.refresh == "r2" && store.load()?.displayName == "Friday")
        #expect(t.requests[0].form.contains("refresh_token=SENTINEL-TT-REFRESH"))
        #expect(try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func aRefreshWithoutANewRefreshTokenIsAnError() async throws {
        let sb = try SocialSandbox()
        try connect(sb, expiresIn: 60)
        let t = ScriptedSocialTransport([socialReply(200, #"{"access_token":"a2","expires_in":7200}"#)])
        let store = TikTokToken.store(paths: sb.paths), client = try oauth(sb, t)
        await #expect(throws: SocialError.remote(code: "no refresh token")) {
            _ = try await client.validAccessToken(store: store, lockFile: TikTokToken.lockFile(paths: sb.paths))
        }
        #expect(store.load()?.refresh == "SENTINEL-TT-REFRESH")
    }

    @Test func twoConcurrentRefreshersRefreshOnce() async throws {
        let sb = try SocialSandbox()
        try connect(sb, expiresIn: 60)
        let t = ScriptedSocialTransport([socialReply(200, #"{"access_token":"a2","expires_in":7200,"refresh_token":"r2"}"#)])
        let lockFile = TikTokToken.lockFile(paths: sb.paths), store = TikTokToken.store(paths: sb.paths)
        let first = try oauth(sb, t), second = try oauth(sb, t)
        // Hold the lock until both have seen the old token and queued up behind it.
        var gate: FileLock? = try await FileLock.acquire(at: lockFile)
        async let one = first.validAccessToken(store: store, lockFile: lockFile)
        async let two = second.validAccessToken(store: store, lockFile: lockFile)
        try await Task.sleep(for: .milliseconds(300))
        #expect(t.requests.isEmpty)
        withExtendedLifetime(gate) {}
        gate = nil
        let tokens = try await [one, two]
        #expect(tokens == ["a2", "a2"] && t.requests.count == 1)
    }

    @Test func disconnectRefreshesThenRevokesAndDeletes() async throws {
        let sb = try SocialSandbox()
        try connect(sb, expiresIn: -10)
        let t = ScriptedSocialTransport([socialReply(200, #"{"access_token":"a2","expires_in":7200,"refresh_token":"r2"}"#), socialReply(200)])
        try await publisher(sb, t).disconnect()
        #expect(t.requests[1].path == "/v2/oauth/revoke/" && t.requests[1].form.contains("token=a2"))
        #expect(TikTokToken.store(paths: sb.paths).load() == nil)
    }
}

@Suite struct TikTokChunkPlanTests {
    @Test(arguments: [
        (Int64(4_000_000), Int64(4_000_000), 1, Int64(4_000_000)),
        (10_000_000, 10_000_000, 1, 10_000_000),
        (25_000_000, 10_000_000, 2, 15_000_000),
        (64_000_001, 10_000_000, 6, 14_000_001),
        (300_000_000, 10_000_000, 30, 10_000_000),
    ])
    func plans(size: Int64, chunk: Int64, count: Int, last: Int64) {
        let plan = TikTokChunkPlan(size: size)
        #expect(plan.chunkSize == chunk && plan.count == count)
        let final = plan.range(count - 1)
        #expect(final.upperBound == size && final.upperBound - final.lowerBound == last)
    }
}

@Suite struct TikTokPublisherTests {
    @Test func sendsAndRecordsBeforeTheFirstByte() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let dir = sb.dir, paths = sb.paths
        let durable = Mutex(false)
        let t = ScriptedSocialTransport([initOK(), socialReply(201), inbox]) {
            let sidecar = try? TikTokSidecar.load(projectDir: dir)
            let session = TikTokSession.store(paths: paths, projectId: "p1")
            let mode = (try? FileManager.default.attributesOfItem(atPath: session.file.path))?[.posixPermissions] as? Int
            durable.withLock { $0 = sidecar?.attempt?.state == .uploading && sidecar?.attempt?.publishId == "pub1" && mode == 0o600 }
        }
        let (result, error) = await sendDraft(sb, t)
        #expect(error == nil && durable.withLock { $0 })
        #expect(result == TikTokUploadResult(publishId: "pub1", status: "SEND_TO_USER_INBOX", caption: "my caption"))
        let put = t.requests[1].request
        #expect(put.httpMethod == "PUT" && put.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(put.value(forHTTPHeaderField: "Content-Range") == "bytes 0-10/11")
        #expect(!t.requests[0].form.contains("caption"), "the caption is never sent")
        #expect(try TikTokSidecar.load(projectDir: dir).sent?.state == .done)
        #expect(TikTokSession.store(paths: paths, projectId: "p1").load() == nil)
        #expect(try String(contentsOf: paths.usageFile, encoding: .utf8).contains("\"service\":\"tiktok\""))
    }

    @Test func multipartGoes206Then201() async throws {
        let sb = try SocialSandbox(bytes: 25_000_000)
        try connect(sb)
        let t = ScriptedSocialTransport([initOK(), socialReply(206), socialReply(201), inbox])
        #expect(await sendDraft(sb, t).1 == nil)
        #expect(t.requests[1].request.value(forHTTPHeaderField: "Content-Range") == "bytes 0-9999999/25000000")
        #expect(t.requests[2].request.value(forHTTPHeaderField: "Content-Range") == "bytes 10000000-24999999/25000000")
    }

    @Test func a416ResumesFromWhatTikTokHas() async throws {
        let sb = try SocialSandbox(bytes: 25_000_000)
        try connect(sb)
        let t = ScriptedSocialTransport([initOK(), socialReply(416), status("PROCESSING_UPLOAD", bytes: 10_000_000), socialReply(201), inbox])
        #expect(await sendDraft(sb, t).1 == nil)
        #expect(t.requests[3].request.value(forHTTPHeaderField: "Content-Range") == "bytes 10000000-24999999/25000000")
    }

    @Test func a403ReinitsOnceWithAWarning() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport([initOK(), socialReply(403), status("PROCESSING_UPLOAD"), initOK("pub2"), socialReply(201), inbox])
        let notices = Notices()
        let (result, _) = await sendDraft(sb, t, notices: notices)
        #expect(result?.publishId == "pub2")
        #expect(notices.lines.withLock { $0 }.contains { $0.contains("5 unposted uploads per 24 hours") })
        let persistent = try SocialSandbox()
        try connect(persistent)
        let again = ScriptedSocialTransport([initOK(), socialReply(403), status("PROCESSING_UPLOAD"), initOK(), socialReply(403), status("PROCESSING_UPLOAD")])
        #expect(await sendDraft(persistent, again).1?.exitCode == 4)
        #expect(again.count(path: "/init/") == 2)
    }

    @Test func a403AfterDeliveryDoesNotReinit() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport([initOK(), socialReply(403), inbox])
        #expect(await sendDraft(sb, t).0?.status == "SEND_TO_USER_INBOX")
        #expect(t.count(path: "/init/") == 1)
    }

    @Test func nonHTTPSUploadURLIsRefused() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport([socialReply(200, #"{"data":{"publish_id":"p","upload_url":"http://evil.test/x"},"error":{"code":"ok"}}"#)])
        #expect(await sendDraft(sb, t).1?.message.contains("https") == true)
        #expect(t.requests.count == 1)
    }

    @Test func sandboxHintDefaultAndCustom() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let denied = socialReply(403, #"{"error":{"code":"scope_not_authorized"}}"#)
        let first = await sendDraft(sb, ScriptedSocialTransport([denied])).1
        #expect(first?.message.contains("must be a sandbox test user. The render is at \(sb.render.standardizedFileURL.path).") == true)
        let env = sb.paths.secretsDir.appendingPathComponent("publish.env")
        var text = try String(contentsOf: env, encoding: .utf8)
        text += "\nTIKTOK_SANDBOX_MESSAGE=ask Friday for access\n"
        try Data(text.utf8).write(to: env)
        let second = await sendDraft(sb, ScriptedSocialTransport([denied])).1
        #expect(second?.message.contains("ask Friday for access") == true)
        let chunk = await sendDraft(sb, ScriptedSocialTransport([initOK(), socialReply(400)])).1
        #expect(chunk?.message.contains("ask Friday for access") == true)
    }

    @Test func interruptedUploadResumesWithoutANewInit() async throws {
        let sb = try SocialSandbox(bytes: 25_000_000)
        try connect(sb)
        #expect(await sendDraft(sb, ScriptedSocialTransport([initOK(), socialReply(206), .failure(.network(code: -1005))])).1?.exitCode == 4)
        let t = ScriptedSocialTransport([status("PROCESSING_UPLOAD", bytes: 10_000_000), socialReply(201), inbox])
        #expect(await sendDraft(sb, t).1 == nil)
        #expect(t.count(path: "/init/") == 0)
    }

    @Test func anOldAddressIsReplaced() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await sendDraft(sb, ScriptedSocialTransport([initOK(), .failure(.network(code: -1005))]))
        let store = TikTokSession.store(paths: sb.paths, projectId: "p1")
        var session = try #require(store.load())
        session.initAt = Date().addingTimeInterval(-56 * 60)
        try store.save(session)
        let t = ScriptedSocialTransport([status("PROCESSING_UPLOAD"), initOK("pub2"), socialReply(201), inbox])
        #expect(await sendDraft(sb, t).0?.publishId == "pub2")
    }

    @Test func failedStatusFetchNeverReinits() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await sendDraft(sb, ScriptedSocialTransport([initOK(), .failure(.network(code: -1005))]))
        let t = ScriptedSocialTransport([.failure(.network(code: -1009))])
        #expect(await sendDraft(sb, t).1?.exitCode == 4)
        #expect(t.count(path: "/init/") == 0)
    }

    @Test func pollTimeoutThenARerunOnlyPolls() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let first = ScriptedSocialTransport([initOK(), socialReply(201)] + Array(repeating: status("PROCESSING_UPLOAD", bytes: 11), count: 24))
        #expect(await sendDraft(sb, first).1?.exitCode == 4)
        #expect(first.remaining == 0)
        #expect(try TikTokSidecar.load(projectDir: sb.dir).attempt?.state == .processing)
        let second = ScriptedSocialTransport([inbox, inbox])
        #expect(await sendDraft(sb, second).1 == nil)
        #expect(second.count(path: "/init/") == 0)
    }

    @Test func doneRefusesWithoutAgain() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await sendDraft(sb, ScriptedSocialTransport([initOK(), socialReply(201), inbox]))
        let t = ScriptedSocialTransport()
        let error = await sendDraft(sb, t).1
        #expect(error?.exitCode == 2 && error?.message.contains("--again") == true && t.requests.isEmpty)
        #expect(await sendDraft(sb, ScriptedSocialTransport([initOK("pub2"), socialReply(201), inbox]), again: true).0?.publishId == "pub2")
    }

    @Test func dryRunPlansChunksOffline() throws {
        let sb = try SocialSandbox(bytes: 25_000_000)
        try connect(sb)
        let t = ScriptedSocialTransport()
        let plan = try publisher(sb, t).plan(projectDir: sb.dir)
        #expect(plan.chunks.count == 2 && plan.account == "Friday" && t.requests.isEmpty)
    }

    @Test(arguments: [(Int64(4_000_000_001), 10.0), (Int64(1000), 601.0)])
    func preflightLimits(bytes: Int64, duration: Double) throws {
        let sb = try SocialSandbox(bytes: bytes, duration: duration)
        try connect(sb)
        #expect(throws: PipelineError.self) { try publisher(sb, ScriptedSocialTransport()).plan(projectDir: sb.dir) }
    }
}
