import Foundation

/// Facebook Login for the Instagram publishing API: dialog, code exchange, long-lived token, account lookup.
public struct MetaOAuth: Sendable {
    public static let port: UInt16 = 8723
    public static let callbackPath = "/callback/"
    public static let redirectHost = "localhost"
    /// Must match the redirect URI registered in the Meta app exactly; used for the dialog and the code exchange.
    public static let redirectURI = "http://localhost:8723/callback/"
    public static let scopes = [
        "instagram_basic", "instagram_content_publish", "pages_show_list", "pages_read_engagement",
    ]

    let appID: String
    let appSecret: String
    let configID: String?
    let transport: any SocialTransport
    let now: @Sendable () -> Date

    public init(keys: PublishKeys, transport: any SocialTransport,
                now: @escaping @Sendable () -> Date = { Date() }) throws(SocialError) {
        appID = try keys.require(PublishKeys.metaAppID)
        appSecret = try keys.require(PublishKeys.metaAppSecret)
        configID = keys.value(for: PublishKeys.metaConfigID)
        self.transport = transport; self.now = now
    }

    public func dialogURL(state: String) throws(SocialError) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.facebook.com"
        components.path = "/\(GraphAPI.version)/dialog/oauth"
        var items: [URLQueryItem] = [
            .init(name: "client_id", value: appID), .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "state", value: state), .init(name: "response_type", value: "code"),
        ]
        items.append(configID.map { URLQueryItem(name: "config_id", value: $0) }
            ?? URLQueryItem(name: "scope", value: Self.scopes.joined(separator: ",")))
        components.queryItems = items
        guard let url = components.url else { throw .invalid("cannot build the sign-in URL") }
        return url
    }

    /// Exchanges the authorization code, then the short-lived token for a long-lived one.
    public func signIn(code: String) async throws(SocialError) -> InstagramToken {
        let short = try await token([
            ("client_id", appID), ("redirect_uri", Self.redirectURI), ("client_secret", appSecret), ("code", code),
        ])
        let long = try await token([
            ("grant_type", "fb_exchange_token"), ("client_id", appID), ("client_secret", appSecret),
            ("fb_exchange_token", short.token),
        ])
        let accounts = try await accounts(userToken: long.token)
        return InstagramToken(userToken: long.token, expiresAt: now().addingTimeInterval(long.seconds), accounts: accounts,
                              selectedUserId: accounts.count == 1 ? accounts.first?.igUserId : nil)
    }

    // The app secret goes in a POST form body, so it is never part of a URL.
    private func token(_ fields: [(String, String)]) async throws(SocialError) -> (token: String, seconds: Double) {
        let request = try GraphAPI.request("POST", path: "oauth/access_token", fields: fields, token: nil, appSecret: nil)
        let response = try await transport.send(request, maxBytes: 65_536)
        guard response.status == 200, let json = response.json, let token = json["access_token"] as? String, !token.isEmpty else {
            if response.status == 200 { throw .remote(code: "no access token") }
            if case .remote(let code) = GraphAPI.error(for: response) { throw .remote(code: code) }
            throw .reconnect
        }
        // A long-lived token without `expires_in` is assumed to last the documented 60 days.
        return (token, (json["expires_in"] as? NSNumber)?.doubleValue ?? 60 * 86_400)
    }

    public func accounts(userToken: String) async throws(SocialError) -> [InstagramAccount] {
        var pages: [(id: String, name: String, token: String)] = []
        var after: String?
        for _ in 0..<5 {
            var fields = [("fields", "id,name,access_token"), ("limit", "100")]
            if let after { fields.append(("after", after)) }
            let json = try await get("me/accounts", fields: fields, token: userToken)
            for entry in json["data"] as? [[String: Any]] ?? [] {
                guard let id = entry["id"] as? String, Self.isID(id), let token = entry["access_token"] as? String else { continue }
                pages.append((id, entry["name"] as? String ?? "", token))
            }
            let paging = json["paging"] as? [String: Any]
            guard paging?["next"] != nil, let cursor = (paging?["cursors"] as? [String: Any])?["after"] as? String else { break }
            after = cursor
        }
        var accounts: [InstagramAccount] = []
        for page in pages {
            let json = try await get(page.id, fields: [("fields", "instagram_business_account{id,username}")], token: userToken)
            guard let ig = json["instagram_business_account"] as? [String: Any], let id = ig["id"] as? String, Self.isID(id) else { continue }
            var username = ig["username"] as? String
            if username == nil {
                username = try await get(id, fields: [("fields", "username")], token: userToken)["username"] as? String
            }
            guard let username, !username.isEmpty, !accounts.contains(where: { $0.igUserId == id }) else { continue }
            accounts.append(InstagramAccount(pageId: page.id, pageName: page.name, pageToken: page.token,
                                             igUserId: id, username: username))
        }
        return accounts
    }

    private func get(_ path: String, fields: [(String, String)], token: String) async throws(SocialError) -> [String: Any] {
        let request = try GraphAPI.request("GET", path: path, fields: fields, token: token, appSecret: appSecret)
        return try GraphAPI.object(try await transport.send(request, maxBytes: 1 << 20))
    }

    static func isID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public func revoke(userToken: String) async throws(SocialError) {
        let request = try GraphAPI.request("DELETE", path: "me/permissions", fields: [], token: userToken, appSecret: appSecret)
        _ = try GraphAPI.object(try await transport.send(request, maxBytes: 65_536))
    }
}
