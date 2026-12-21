import EditDayCore
import EditDayServices
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

private let uri = "https://rupload.facebook.com/ig-api-upload/v27.0/555?sig=SENTINEL-URI"
private func limit(_ usage: Int = 1) -> Result<SocialResponse, SocialError> {
    socialReply(200, #"{"data":[{"quota_usage":\#(usage),"config":{"quota_total":50}}]}"#)
}
private let container = socialReply(200, #"{"id":"555","uri":"\#(uri)"}"#)
private let bytesOK = socialReply(200, #"{"success":true}"#)
private func state(_ code: String, bytes: Int? = nil) -> Result<SocialResponse, SocialError> {
    let video = bytes.map { #","video_status":{"uploading_phase":{"bytes_transferred":\#($0)}}"# } ?? ""
    return socialReply(200, #"{"id":"555","status_code":"\#(code)"\#(video)}"#)
}
private let published = socialReply(200, #"{"id":"999"}"#)
private let link = socialReply(200, #"{"permalink":"https://www.instagram.com/reel/abc/"}"#)
private let happy = [limit(), container, bytesOK, state("FINISHED"), published, link]

private func connect(_ sb: SocialSandbox, names: [String] = ["friday"], selected: Bool = true) throws {
    let accounts = names.enumerated().map {
        InstagramAccount(pageId: "1\($0.offset)", pageName: "Page", pageToken: "SENTINEL-PAGE-TOKEN",
                         igUserId: "70\($0.offset)", username: $0.element)
    }
    try InstagramToken.store(paths: sb.paths).save(InstagramToken(
        userToken: "SENTINEL-USER-TOKEN", expiresAt: Date().addingTimeInterval(50 * 86_400), accounts: accounts,
        selectedUserId: selected ? accounts.first?.igUserId : nil))
}

private func publisher(_ sb: SocialSandbox, _ t: ScriptedSocialTransport) -> InstagramPublisher {
    InstagramPublisher(paths: sb.paths, secrets: sb.secrets, transport: t, sleep: { _ in }, loopbackTimeout: .milliseconds(300))
}

private func post(_ sb: SocialSandbox, _ t: ScriptedSocialTransport, caption: String = "hello", confirm: String? = "friday",
                  again: Bool = false, retry: Bool = false) async throws(PipelineError) -> InstagramUploadResult {
    try await publisher(sb, t).upload(projectDir: sb.dir, caption: caption, confirmAccount: confirm, again: again, retryPublish: retry)
}

private func failure(_ sb: SocialSandbox, _ t: ScriptedSocialTransport, caption: String = "hello", confirm: String? = "friday",
                     again: Bool = false, retry: Bool = false) async -> PublishError? {
    await publishFailure { () async throws(PipelineError) in
        try await post(sb, t, caption: caption, confirm: confirm, again: again, retry: retry)
    }
}

@Suite struct InstagramOAuthTests {
    private func oauth(_ sb: SocialSandbox, _ env: [String: String] = [:], _ t: ScriptedSocialTransport = .init()) throws -> MetaOAuth {
        try MetaOAuth(keys: PublishKeys(paths: sb.paths, secrets: Secrets(environment: env, paths: sb.paths)), transport: t)
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    @Test func dialogUsesScopeOrConfigID() throws {
        let sb = try SocialSandbox()
        let plain = query(try oauth(sb).dialogURL(state: "s"))
        #expect(plain["scope"] == "instagram_basic,instagram_content_publish,pages_show_list,pages_read_engagement")
        #expect(plain["config_id"] == nil && plain["client_id"] == "app1" && plain["state"] == "s")
        #expect(plain["redirect_uri"] == "http://localhost:8723/callback/" && plain["response_type"] == "code")
        let configured = query(try oauth(sb, ["META_CONFIG_ID": "cfg9"]).dialogURL(state: "s"))
        #expect(configured["config_id"] == "cfg9" && configured["scope"] == nil)
    }

    @Test func exchangesArePOSTBodiesAndGraphCallsUseBearerPlusProof() async throws {
        let sb = try SocialSandbox()
        let t = ScriptedSocialTransport([
            socialReply(200, #"{"access_token":"short1"}"#),
            socialReply(200, #"{"access_token":"long1","expires_in":5184000}"#),
            socialReply(200, #"{"data":[{"id":"11","name":"P","access_token":"pt"}]}"#),
            socialReply(200, #"{"instagram_business_account":{"id":"701","username":"friday"}}"#),
        ])
        let token = try await oauth(sb, [:], t).signIn(code: "code1")
        #expect(token.userToken == "long1" && token.selected?.username == "friday" && token.selected?.pageToken == "pt")
        let calls = t.requests
        for exchange in calls.prefix(2) {
            #expect(exchange.request.httpMethod == "POST" && exchange.query.isEmpty)
            #expect(exchange.path == "/v27.0/oauth/access_token")
            #expect(exchange.form.contains("client_secret=\(SocialSandbox.appSecret)"))
        }
        #expect(calls[0].form.contains("code=code1") && calls[0].form.contains("redirect_uri=http%3A%2F%2Flocalhost%3A8723%2Fcallback%2F"))
        #expect(calls[1].form.contains("grant_type=fb_exchange_token") && calls[1].form.contains("fb_exchange_token=short1"))
        for call in calls.suffix(2) {
            #expect(call.request.value(forHTTPHeaderField: "Authorization") == "Bearer long1")
            #expect(call.query.contains("appsecret_proof=") && !call.query.contains("long1") && !call.query.contains("access_token="))
        }
    }

    @Test func pagesWithoutInstagramGiveNoAccounts() async throws {
        let sb = try SocialSandbox()
        let t = ScriptedSocialTransport([socialReply(200, #"{"data":[{"id":"11","access_token":"pt"}]}"#), socialReply(200, #"{"id":"11"}"#)])
        #expect(try await oauth(sb, [:], t).accounts(userToken: "x").isEmpty)
    }

    @Test func severalAccountsAreLeftUnselected() async throws {
        let sb = try SocialSandbox()
        let t = ScriptedSocialTransport([
            socialReply(200, #"{"access_token":"s"}"#), socialReply(200, #"{"access_token":"l"}"#),
            socialReply(200, #"{"data":[{"id":"11","access_token":"a"},{"id":"12","access_token":"b"}]}"#),
            socialReply(200, #"{"instagram_business_account":{"id":"701","username":"one"}}"#),
            socialReply(200, #"{"instagram_business_account":{"id":"702","username":"two"}}"#),
        ])
        let token = try await oauth(sb, [:], t).signIn(code: "c")
        #expect(token.accounts.count == 2 && token.selected == nil)
    }

    @Test func connectWithAccountAndValidTokenSkipsOAuth() async throws {
        let sb = try SocialSandbox()
        try connect(sb, names: ["one", "two"], selected: false)
        let t = ScriptedSocialTransport()
        let name = try await publisher(sb, t).connect(account: "@Two") { _ in Issue.record("browser opened") }
        #expect(name == "two" && t.requests.isEmpty)
        #expect(InstagramToken.store(paths: sb.paths).load()?.selected?.username == "two")
        let error = await publishFailure { () async throws(PipelineError) in
            try await publisher(sb, t).connect(account: "nobody") { _ in }
        }
        #expect(error?.exitCode == 1 && error?.message.contains("@one") == true)
    }

    @Test func connectWithoutKeysNamesTheFile() async throws {
        let sb = try SocialSandbox()
        try FileManager.default.removeItem(at: sb.paths.secretsDir.appendingPathComponent("publish.env"))
        let error = await publishFailure { () async throws(PipelineError) in
            try await publisher(sb, ScriptedSocialTransport()).connect { _ in Issue.record("browser opened") }
        }
        #expect(error?.exitCode == 1 && error?.message.contains("publish.env") == true)
    }

    @Test func receiverAdvertisesTheRegisteredRedirect() async throws {
        let receiver = try LoopbackReceiver(state: "x", port: MetaOAuth.port, path: MetaOAuth.callbackPath,
                                            redirectHost: MetaOAuth.redirectHost, serviceName: "Instagram")
        defer { receiver.cancel() }
        do {
            try await receiver.start()
        } catch {
            // Something else on this machine holds 8723; the message is the contract then.
            #expect(error == .io("port 8723 is in use; close the other sign-in"))
            return
        }
        #expect(receiver.redirectURI == "http://localhost:8723/callback/")
        #expect(MetaOAuth.redirectURI == "http://localhost:8723/callback/")
    }
}

@Suite struct InstagramPublisherTests {
    @Test func postsInOrderAndRecordsBeforeTheFirstByte() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let dir = sb.dir, paths = sb.paths
        let durable = Mutex(false)
        let t = ScriptedSocialTransport(happy) {
            let sidecar = try? InstagramSidecar.load(projectDir: dir)
            let session = InstagramSession.store(paths: paths, projectId: "p1")
            let mode = (try? FileManager.default.attributesOfItem(atPath: session.file.path))?[.posixPermissions] as? Int
            durable.withLock { $0 = sidecar?.attempt?.state == .uploading && mode == 0o600 }
        }
        let result = try await post(sb, t)
        #expect(durable.withLock { $0 })
        #expect(result == InstagramUploadResult(mediaId: "999", permalink: "https://www.instagram.com/reel/abc/", account: "friday"))
        #expect(t.remaining == 0)
        let upload = t.requests[2]
        #expect(upload.request.value(forHTTPHeaderField: "Authorization") == "OAuth SENTINEL-USER-TOKEN")
        #expect(upload.request.value(forHTTPHeaderField: "offset") == "0" && upload.request.value(forHTTPHeaderField: "file_size") == "11")
        #expect(upload.body == Data("tiny render".utf8))
        #expect(t.requests[1].form.contains("media_type=REELS") && t.requests[1].form.contains("share_to_feed=true"))
        let sidecar = try InstagramSidecar.load(projectDir: dir)
        #expect(sidecar.published?.state == .done && sidecar.published?.mediaId == "999")
        #expect(InstagramSession.store(paths: paths, projectId: "p1").load() == nil)
        #expect(try String(contentsOf: paths.usageFile, encoding: .utf8).contains("\"service\":\"instagram\""))
        let file = dir.appendingPathComponent("publish.instagram.json")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func jsonResultHasOnlyTheThreeKeys() throws {
        let result = InstagramUploadResult(mediaId: "1", permalink: "https://www.instagram.com/reel/a/", account: "friday")
        let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        #expect(Set(object.keys) == ["mediaId", "permalink", "account"])
    }

    @Test func oversizeIsRefusedBeforeAnyNetwork() async throws {
        let sb = try SocialSandbox(bytes: 301_000_000)
        try connect(sb)
        let t = ScriptedSocialTransport()
        let error = await failure(sb, t)
        #expect(error == .invalid("Render is 301 MB; Instagram accepts up to 300 MB. Shorten the edit; transcoding is not available yet."))
        #expect(t.requests.isEmpty)
    }

    @Test(arguments: [2.0, 901.0]) func durationIsChecked(seconds: Double) async throws {
        let sb = try SocialSandbox(duration: seconds)
        try connect(sb)
        let t = ScriptedSocialTransport()
        #expect(await failure(sb, t)?.message.contains("between 3 seconds and 15 minutes") == true)
        #expect(t.requests.isEmpty)
    }

    @Test(arguments: [String(repeating: "#a ", count: 31), String(repeating: "@a ", count: 21), String(repeating: "x", count: 2201)])
    func captionLimits(caption: String) async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport()
        #expect(await failure(sb, t, caption: caption)?.exitCode == 1)
        #expect(t.requests.isEmpty)
    }

    @Test(arguments: [nil, "someoneelse"] as [String?]) func confirmAccountIsRequired(confirm: String?) async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport()
        let error = await failure(sb, t, confirm: confirm)
        #expect(error?.exitCode == 1 && error?.message.contains("--confirm-account friday") == true)
        #expect(t.requests.isEmpty)
    }

    @Test func staleRenderIsRefused() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        try sb.store.mutate(command: "edit") { $0.title = "Changed"; return "edited" }
        #expect(await failure(sb, ScriptedSocialTransport()) == .invalid("No final render of v1. Render first."))
    }

    @Test func dryRunSendsAndWritesNothing() throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport()
        let plan = try publisher(sb, t).plan(projectDir: sb.dir, caption: "hi", shareToFeed: true, confirmAccount: "friday")
        #expect(plan.account == "friday" && plan.bytes == 11 && plan.duration == 10)
        #expect(t.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sb.dir.appendingPathComponent("publish.instagram.json").path))
        #expect(!FileManager.default.fileExists(atPath: sb.dir.appendingPathComponent("publish.lock").path))
    }

    @Test func publishingLimitStopsBeforeAContainer() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport([limit(50)])
        #expect(await failure(sb, t)?.message.contains("publishing limit") == true)
        #expect(t.requests.count == 1)
    }

    @Test func interruptedUploadResumesAtTheReportedOffset() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        #expect(await failure(sb, ScriptedSocialTransport([limit(), container, .failure(.network(code: -1005))]))?.exitCode == 4)
        let t = ScriptedSocialTransport([state("IN_PROGRESS", bytes: 5), bytesOK, state("FINISHED"), published, link])
        _ = try await post(sb, t)
        #expect(t.requests[1].request.value(forHTTPHeaderField: "offset") == "5")
        #expect(t.requests[1].body == Data("render".utf8))
        #expect(t.count(path: "/media") == 0)
    }

    @Test func missingVideoStatusFieldFallsBackAndResumesFromZero() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, .failure(.network(code: -1005))]))
        let t = ScriptedSocialTransport([
            socialReply(400, #"{"error":{"code":100}}"#), state("IN_PROGRESS"), bytesOK, state("FINISHED"), published, link,
        ])
        _ = try await post(sb, t)
        #expect(t.requests[2].request.value(forHTTPHeaderField: "offset") == "0")
    }

    @Test func pollTimeoutIsExit4ThenARerunPublishesOnce() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let first = ScriptedSocialTransport([limit(), container, bytesOK] + Array(repeating: state("IN_PROGRESS"), count: 40))
        let error = await failure(sb, first)
        #expect(error?.exitCode == 4 && first.remaining == 0 && first.count(path: "/media_publish") == 0)
        #expect(try InstagramSidecar.load(projectDir: sb.dir).attempt?.state == .processing)
        let second = ScriptedSocialTransport([state("IN_PROGRESS"), state("FINISHED"), published, link])
        _ = try await post(sb, second)
        #expect(second.count(path: "/media_publish") == 1 && second.remaining == 0)
    }

    @Test(arguments: [
        Result<SocialResponse, SocialError>.failure(.network(code: -1001)), socialReply(500, "oops"),
        socialReply(200, "not json"), socialReply(400, #"{"error":{"code":2}}"#), .failure(.cancelled),
    ])
    func ambiguousPublishIsNeverRepeatedWithoutTheFlag(answer: Result<SocialResponse, SocialError>) async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let first = ScriptedSocialTransport([limit(), container, bytesOK, state("FINISHED"), answer])
        let error = await failure(sb, first)
        #expect(error == .socialUnknownOutcome("Instagram may already have posted this. Check @friday, then rerun with `--retry-publish`"))
        #expect(error?.exitCode == 2)
        #expect(try InstagramSidecar.load(projectDir: sb.dir).attempt?.state == .unknownOutcome)
        for again in [false, true] {
            let rerun = ScriptedSocialTransport([state("FINISHED")])
            #expect(await failure(sb, rerun, again: again)?.exitCode == 2)
            #expect(rerun.count(path: "/media_publish") == 0 && rerun.requests.count == 1)
        }
        let retry = ScriptedSocialTransport([state("FINISHED"), published, link])
        let result = try await post(sb, retry, retry: true)
        #expect(result.mediaId == "999" && retry.count(path: "/media_publish") == 1 && retry.count(path: "/media") == 0)
    }

    @Test func definiteRejectionIsNotAnUnknownOutcome() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport([limit(), container, bytesOK, state("FINISHED"), socialReply(400, #"{"error":{"code":9007,"error_subcode":2207027}}"#)])
        #expect(await failure(sb, t) == .remote("Instagram: request failed (HTTP 400, code 9007, subcode 2207027)"))
        #expect(try InstagramSidecar.load(projectDir: sb.dir).attempt?.state == .processing)
    }

    @Test func aCrashAfterMarkingTheAttemptIsUnknown() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, bytesOK, state("FINISHED"), .failure(.network(code: -1001))]))
        var sidecar = try InstagramSidecar.load(projectDir: sb.dir)
        sidecar.attempt?.state = .publishAttempted
        try sidecar.save(projectDir: sb.dir)
        let t = ScriptedSocialTransport([state("FINISHED")])
        #expect(await failure(sb, t)?.exitCode == 2)
        #expect(t.count(path: "/media_publish") == 0)
    }

    @Test func unknownSurvivesDisconnectAndReconnect() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, bytesOK, state("FINISHED"), .failure(.network(code: -1001))]))
        let revoke = ScriptedSocialTransport([socialReply(200, #"{"success":true}"#)])
        try await publisher(sb, revoke).disconnect()
        #expect(revoke.requests.first?.request.httpMethod == "DELETE" && revoke.requests.first?.path == "/v27.0/me/permissions")
        #expect(InstagramToken.store(paths: sb.paths).load() == nil)
        #expect(InstagramSession.store(paths: sb.paths, projectId: "p1").load() == nil)
        try connect(sb)
        let rerun = ScriptedSocialTransport([state("FINISHED")])
        #expect(await failure(sb, rerun)?.exitCode == 2)
        #expect(rerun.count(path: "/media_publish") == 0 && rerun.count(path: "/media") == 0)
    }

    @Test func goneContainerStillBlocksWithoutTheFlag() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, bytesOK, state("FINISHED"), .failure(.network(code: -1001))]))
        let t = ScriptedSocialTransport([socialReply(400, #"{"error":{"code":100,"error_subcode":33}}"#)])
        #expect(await failure(sb, t)?.exitCode == 2)
        #expect(t.count(path: "/media_publish") == 0)
    }

    @Test(arguments: [#"{"error":{"code":24}}"#, #"{"error":{"code":4}}"#, #"{"error":{"code":10,"error_subcode":33}}"#])
    func otherClientErrorsAreNotAGoneContainer(body: String) async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, bytesOK, state("FINISHED"), .failure(.network(code: -1001))]))
        let t = ScriptedSocialTransport([socialReply(400, body)] + happy)
        #expect(await failure(sb, t, retry: true)?.exitCode == 4)
        #expect(t.requests.count == 1)
    }

    @Test(arguments: [#"{"id":"555"}"#, #"{"id":"555","status_code":"SOMETHING_NEW"}"#])
    func retryWithAnUnknownStatusStartsNothing(body: String) async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, bytesOK, state("FINISHED"), .failure(.network(code: -1001))]))
        let t = ScriptedSocialTransport([socialReply(200, body)] + happy)
        #expect(await failure(sb, t, retry: true)?.exitCode == 2)
        #expect(t.requests.count == 1)
        #expect(try InstagramSidecar.load(projectDir: sb.dir).attempt?.state == .unknownOutcome)
    }

    @Test func publishedContainerSettlesAsDone() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, bytesOK, state("FINISHED"), .failure(.network(code: -1001))]))
        let t = ScriptedSocialTransport([state("PUBLISHED")])
        let result = try await post(sb, t)
        #expect(result == InstagramUploadResult(account: "friday"))
        #expect(t.requests.count == 1, "no permalink lookup without a stored media id")
        #expect(try InstagramSidecar.load(projectDir: sb.dir).published?.state == .done)
    }

    @Test func expiredBeforeAnAttemptGetsANewContainer() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, .failure(.network(code: -1005))]))
        let t = ScriptedSocialTransport([state("EXPIRED")] + happy)
        _ = try await post(sb, t)
        #expect(t.count(path: "/media") == 1 && t.remaining == 0)
    }

    @Test func changedCaptionBeforeAnAttemptGetsANewContainer() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = await failure(sb, ScriptedSocialTransport([limit(), container, .failure(.network(code: -1005))]))
        let t = ScriptedSocialTransport(happy)
        _ = try await post(sb, t, caption: "different")
        #expect(t.remaining == 0)
    }

    @Test func processingErrorSurfacesTheSubcode() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let t = ScriptedSocialTransport([limit(), container, bytesOK, socialReply(200, #"{"status_code":"ERROR","status":"Error 2207026"}"#)])
        let error = await failure(sb, t)
        #expect(error?.exitCode == 4 && error?.message.contains("2207026") == true)
        #expect(t.count(path: "/media_publish") == 0)
    }

    @Test func doneRefusesWithoutAgain() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = try await post(sb, ScriptedSocialTransport(happy))
        let t = ScriptedSocialTransport()
        let error = await failure(sb, t)
        #expect(error?.exitCode == 2 && error?.message.contains("--again") == true && t.requests.isEmpty)
        _ = try await post(sb, ScriptedSocialTransport(happy), again: true)
    }

    @Test func failedAgainKeepsThePostedRecord() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        _ = try await post(sb, ScriptedSocialTransport(happy))
        _ = await failure(sb, ScriptedSocialTransport([limit(), socialReply(500)]), again: true)
        #expect(await failure(sb, ScriptedSocialTransport())?.exitCode == 2)
    }

    @Test func unreadableSidecarIsRefused() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        try Data("{broken".utf8).write(to: sb.dir.appendingPathComponent("publish.instagram.json"))
        let t = ScriptedSocialTransport()
        #expect(await failure(sb, t)?.message.contains("cannot read") == true)
        #expect(t.requests.isEmpty)
    }

    @Test func lockHeldByAnotherUploadIsExit2() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let lock = try PublishLock.acquire(projectDir: sb.dir)
        #expect(await failure(sb, ScriptedSocialTransport()) == .inProgress)
        withExtendedLifetime(lock) {}
    }

    @Test func renderChangingDuringTheTransferStopsBeforePublish() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let render = sb.render
        let t = ScriptedSocialTransport(happy) { try? Data("something else entirely".utf8).write(to: render) }
        #expect(await failure(sb, t)?.exitCode == 1)
        #expect(t.count(path: "/media_publish") == 0)
    }

    @Test func publishJSONIsByteIdenticalAndStillDecodes() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let file = sb.dir.appendingPathComponent("publish.json")
        let old = Data(#"{"drafts":{"description":"d","privacy":"private","title":"T"},"youtube":{}}"#.utf8)
        try old.write(to: file)
        _ = try await post(sb, ScriptedSocialTransport(happy))
        #expect(try Data(contentsOf: file) == old)
        #expect(try PublishRecord.load(projectDir: sb.dir).drafts?.title == "T")
    }

    @Test func offlineStatus() async throws {
        let sb = try SocialSandbox()
        let t = ScriptedSocialTransport()
        #expect(publisher(sb, t).status(projectDir: nil).humanLines == ["keys: configured", "not connected (eday publish instagram connect)"])
        try connect(sb)
        let status = publisher(sb, t).status(projectDir: sb.dir)
        #expect(status.account == "friday" && (status.daysLeft ?? 0) >= 49 && t.requests.isEmpty)
    }
}
