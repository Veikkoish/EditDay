import EditDayCore
@testable import EditDayServices
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct SocialLeakTests {
    static let sentinels = [
        "SENTINEL", "OAuth SENTINEL", "Bearer SENTINEL", "rupload.facebook.com", "upload_token", "ig-api-upload",
    ]

    private func check(_ texts: [String]) {
        for text in texts {
            for sentinel in Self.sentinels { #expect(!text.contains(sentinel), "leaked \(sentinel)") }
        }
    }

    /// Error text a hostile or chatty server could try to get into our output.
    private let leaky = """
    {"error":{"code":190001,"message":"SENTINEL-USER-TOKEN SENTINEL-APP-SECRET code=SENTINEL-CODE \
    https://rupload.facebook.com/ig-api-upload/v27.0/555?sig=SENTINEL-URI OAuth SENTINEL-USER-TOKEN"}}
    """

    @Test func descriptionsAreRedacted() throws {
        let account = InstagramAccount(pageId: "1", pageName: "P", pageToken: "SENTINEL-PAGE-TOKEN", igUserId: "2", username: "friday")
        let token = InstagramToken(userToken: "SENTINEL-USER-TOKEN", expiresAt: Date(), accounts: [account], selectedUserId: "2")
        let uri = try #require(InstagramUploadURI("https://rupload.facebook.com/ig-api-upload/v27.0/555?sig=SENTINEL-URI"))
        let url = try #require(TikTokUploadURL("https://example.test/?upload_token=SENTINEL-UPLOAD-URL"))
        let tiktok = TikTokToken(access: "SENTINEL-TT-ACCESS", expiry: Date(), refresh: "SENTINEL-TT-REFRESH",
                                 refreshExpiry: Date(), openId: "o", displayName: "Friday", scopes: [])
        var texts: [String] = []
        for value in [account, token, uri, url, tiktok, InstagramSession(containerId: "555", uri: uri),
                      TikTokSession(publishId: "p", url: url, initAt: Date(), plan: TikTokChunkPlan(size: 1)),
                      InstagramContainer(id: "555", uri: uri)] as [any Sendable] {
            texts.append("\(value)")
            texts.append(String(reflecting: value))
            var dumped = ""
            dump(value, to: &dumped)
            texts.append(dumped)
        }
        check(texts)
    }

    @Test func uploadURLsRejectOtherHostsAndSchemes() {
        #expect(InstagramUploadURI("https://evil.test/ig-api-upload") == nil)
        #expect(InstagramUploadURI("http://rupload.facebook.com/x") == nil)
        #expect(InstagramUploadURI("https://rupload.facebook.com@evil.test/x") == nil)
        #expect(TikTokUploadURL("http://example.test/x") == nil)
    }

    @Test func instagramOutputsAndErrorsHaveNoSecrets() async throws {
        let sb = try SocialSandbox()
        let account = InstagramAccount(pageId: "1", pageName: "P", pageToken: "SENTINEL-PAGE-TOKEN", igUserId: "701", username: "friday")
        try InstagramToken.store(paths: sb.paths).save(InstagramToken(
            userToken: "SENTINEL-USER-TOKEN", expiresAt: Date().addingTimeInterval(86_400 * 30), accounts: [account], selectedUserId: "701"))
        let container = socialReply(200, #"{"id":"555","uri":"https://rupload.facebook.com/ig-api-upload/v27.0/555?sig=SENTINEL-URI"}"#)
        let limit = socialReply(200, #"{"data":[]}"#)
        let scripts: [[Result<SocialResponse, SocialError>]] = [
            [socialReply(400, leaky)],
            [limit, socialReply(400, leaky)],
            [limit, container, socialReply(400, leaky)],
            [limit, container, socialReply(200, #"{"success":true}"#), socialReply(200, #"{"status_code":"ERROR","status":"https://rupload.facebook.com/?t=x"}"#)],
            [limit, container, socialReply(200, #"{"success":true}"#), socialReply(200, #"{"status_code":"FINISHED"}"#), socialReply(500, leaky)],
            [socialReply(400, leaky)],
        ]
        var texts: [String] = []
        for script in scripts {
            let publisher = InstagramPublisher(paths: sb.paths, secrets: sb.secrets, transport: ScriptedSocialTransport(script), sleep: { _ in })
            do {
                let result = try await publisher.upload(projectDir: sb.dir, caption: "c", confirmAccount: "friday")
                texts += result.humanLines
            } catch {
                texts.append(error.message)
                texts.append("\(error)")
            }
            let status = publisher.status(projectDir: sb.dir)
            texts += status.humanLines
            texts.append(String(decoding: try JSONEncoder().encode(status), as: UTF8.self))
        }
        texts.append(try String(contentsOf: sb.dir.appendingPathComponent("publish.instagram.json"), encoding: .utf8))
        let oauth = try MetaOAuth(keys: PublishKeys(paths: sb.paths, secrets: sb.secrets), transport: ScriptedSocialTransport([socialReply(400, leaky)]))
        do { _ = try await oauth.signIn(code: "SENTINEL-CODE") } catch {
            texts.append(error.message)
            texts.append("\(error)")
        }
        check(texts)
    }

    @Test func tiktokOutputsAndErrorsHaveNoSecrets() async throws {
        let sb = try SocialSandbox()
        let store = TikTokToken.store(paths: sb.paths)
        try store.save(TikTokToken(access: "SENTINEL-TT-ACCESS", expiry: Date().addingTimeInterval(7200), refresh: "SENTINEL-TT-REFRESH",
                                   refreshExpiry: Date().addingTimeInterval(86_400), openId: "o1", displayName: "Friday", scopes: TikTokOAuth.scopes))
        let url = #"{"data":{"publish_id":"pub1","upload_url":"https://example.test/?upload_token=SENTINEL-UPLOAD-URL"},"error":{"code":"ok"}}"#
        let leaky = #"{"error":{"code":"bad","message":"SENTINEL-TT-ACCESS SENTINEL-CLIENT-SECRET"}}"#
        let scripts: [[Result<SocialResponse, SocialError>]] = [
            [socialReply(400, leaky)],
            [socialReply(200, url), socialReply(400, leaky)],
            [socialReply(400, leaky)],
        ]
        var texts: [String] = []
        for script in scripts {
            let publisher = TikTokPublisher(paths: sb.paths, secrets: sb.secrets, transport: ScriptedSocialTransport(script), sleep: { _ in })
            do {
                let result = try await publisher.upload(projectDir: sb.dir)
                texts += result.humanLines
            } catch {
                texts.append(error.message)
                texts.append("\(error)")
            }
            texts += publisher.status(projectDir: sb.dir).humanLines
        }
        texts.append(try String(contentsOf: sb.dir.appendingPathComponent("publish.tiktok.json"), encoding: .utf8))
        let oauth = try TikTokOAuth(keys: PublishKeys(paths: sb.paths, secrets: sb.secrets), transport: ScriptedSocialTransport([
            socialReply(400, #"{"error":"invalid_request","error_description":"SENTINEL-CODE SENTINEL-VERIFIER SENTINEL-CLIENT-SECRET"}"#),
        ]))
        do { _ = try await oauth.signIn(code: "SENTINEL-CODE", verifier: "SENTINEL-VERIFIER", redirectURI: "http://127.0.0.1:1/callback/") } catch {
            texts.append(error.message)
            texts.append("\(error)")
        }
        check(texts)
    }

    @Test func doctorShowsPresenceOnly() throws {
        let sb = try SocialSandbox()
        let doctor = Doctor(paths: sb.paths, secrets: sb.secrets, searchDirs: [], environment: [:]).run()
        #expect(doctor.humanLines.contains("[ok] META_APP_SECRET: set (secrets/publish.env)"))
        #expect(doctor.humanLines.contains { $0.contains("Instagram: not connected") })
        #expect(doctor.humanLines.contains { $0.contains("TikTok: not connected") })
        let account = InstagramAccount(pageId: "1", pageName: "P", pageToken: "SENTINEL-PAGE-TOKEN", igUserId: "2", username: "friday")
        try InstagramToken.store(paths: sb.paths).save(InstagramToken(
            userToken: "SENTINEL-USER-TOKEN", expiresAt: Date().addingTimeInterval(86_400 * 30.5), accounts: [account], selectedUserId: "2"))
        try TikTokToken.store(paths: sb.paths).save(TikTokToken(access: "SENTINEL-TT-ACCESS", expiry: Date(), refresh: "SENTINEL-TT-REFRESH",
                                   refreshExpiry: Date(), openId: "o1", displayName: "Friday", scopes: []))
        let connected = Doctor(paths: sb.paths, secrets: sb.secrets, searchDirs: [], environment: [:]).run()
        #expect(connected.humanLines.contains("[ok] Instagram: connected as @friday (30 days left)"))
        #expect(connected.humanLines.contains("[ok] TikTok: connected as Friday"))
        check(connected.humanLines + [String(decoding: try JSONEncoder().encode(connected), as: UTF8.self)])
    }
}
