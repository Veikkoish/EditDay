import EditDayCore
import EditDayServices
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// A signed-in Instagram connection with made-up accounts.
func connectInstagram(_ sb: SocialSandbox, names: [String] = ["friday"], selected: Bool = true) throws {
    let accounts = names.enumerated().map {
        InstagramAccount(pageId: "1\($0.offset)", pageName: "Page", pageToken: "SENTINEL-PAGE-TOKEN",
                         igUserId: "70\($0.offset)", username: $0.element)
    }
    try InstagramToken.store(paths: sb.paths).save(InstagramToken(
        userToken: "SENTINEL-USER-TOKEN", expiresAt: Date().addingTimeInterval(50 * 86_400), accounts: accounts,
        selectedUserId: selected ? accounts.first?.igUserId : nil))
}

func instagramPublisher(_ sb: SocialSandbox, _ t: ScriptedSocialTransport) -> InstagramPublisher {
    InstagramPublisher(paths: sb.paths, secrets: sb.secrets, transport: t, sleep: { _ in }, loopbackTimeout: .milliseconds(300))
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
        try connectInstagram(sb, names: ["one", "two"], selected: false)
        let t = ScriptedSocialTransport()
        let name = try await instagramPublisher(sb, t).connect(account: "@Two") { _ in Issue.record("browser opened") }
        #expect(name == "two" && t.requests.isEmpty)
        #expect(InstagramToken.store(paths: sb.paths).load()?.selected?.username == "two")
        let error = await publishFailure { () async throws(PipelineError) in
            try await instagramPublisher(sb, t).connect(account: "nobody") { _ in }
        }
        #expect(error?.exitCode == 1 && error?.message.contains("@one") == true)
    }

    @Test func connectWithoutKeysNamesTheFile() async throws {
        let sb = try SocialSandbox()
        try FileManager.default.removeItem(at: sb.paths.secretsDir.appendingPathComponent("publish.env"))
        let error = await publishFailure { () async throws(PipelineError) in
            try await instagramPublisher(sb, ScriptedSocialTransport()).connect { _ in Issue.record("browser opened") }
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
