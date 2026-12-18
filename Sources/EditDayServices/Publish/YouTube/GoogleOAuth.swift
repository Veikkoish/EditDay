import Foundation

/// Installed-app OAuth against Google (loopback redirect + PKCE).
public struct GoogleOAuth: Sendable {
    public static let scopes = [
        "https://www.googleapis.com/auth/youtube.upload", "https://www.googleapis.com/auth/youtube.readonly",
    ]

    let config: GoogleClientConfig
    let transport: any GoogleTransport
    let now: @Sendable () -> Date

    public init(config: GoogleClientConfig, transport: any GoogleTransport, now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config; self.transport = transport; self.now = now
    }

    public func authorizationURL(pkce: PKCE, redirectURI: String) throws(YouTubeError) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "accounts.google.com"
        components.path = "/o/oauth2/v2/auth"
        components.queryItems = [
            .init(name: "client_id", value: config.clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: pkce.challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: pkce.state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]
        guard let url = components.url else { throw .badResponse("cannot build the sign-in URL") }
        return url
    }

    public func exchange(code: String, verifier: String, redirectURI: String) async throws(YouTubeError) -> YouTubeToken {
        let reply = try await token([
            ("grant_type", "authorization_code"), ("code", code), ("code_verifier", verifier),
            ("redirect_uri", redirectURI), ("client_id", config.clientID), ("client_secret", config.clientSecret),
        ])
        guard let refresh = reply.refreshToken, !refresh.isEmpty else { throw .reconnectRequired }
        return YouTubeToken(refreshToken: refresh, accessToken: reply.accessToken, expiresAt: reply.expiresAt,
                            scopes: reply.scopes ?? Self.scopes)
    }

    public func refresh(_ old: YouTubeToken) async throws(YouTubeError) -> YouTubeToken {
        guard !old.refreshToken.isEmpty else { throw .reconnectRequired }
        let reply = try await token([
            ("grant_type", "refresh_token"), ("refresh_token", old.refreshToken),
            ("client_id", config.clientID), ("client_secret", config.clientSecret),
        ])
        var updated = old
        updated.accessToken = reply.accessToken
        updated.expiresAt = reply.expiresAt
        if let refresh = reply.refreshToken, !refresh.isEmpty { updated.refreshToken = refresh }
        if let scopes = reply.scopes { updated.scopes = scopes }
        return updated
    }

    public func revoke(_ token: YouTubeToken) async throws(YouTubeError) {
        let request = try Self.formRequest("https://oauth2.googleapis.com/revoke", [("token", token.refreshToken)])
        let response = try await transport.send(request, maxBytes: 65_536)
        guard response.status == 200 else { throw .http(status: response.status) }
    }

    /// The stored access token, refreshed (and saved) when fewer than 60 s remain or `force` is set.
    public func validAccessToken(store: TokenStore, force: Bool = false) async throws(YouTubeError) -> String {
        guard let token = store.load() else { throw .reconnectRequired }
        if !force, token.expiresAt.timeIntervalSince(now()) >= 60 { return token.accessToken }
        let updated = try await refresh(token)
        try store.save(updated)
        return updated.accessToken
    }

    private struct Reply {
        var accessToken: String
        var refreshToken: String?
        var expiresAt: Date
        var scopes: [String]?
    }

    private func token(_ fields: [(String, String)]) async throws(YouTubeError) -> Reply {
        let request = try Self.formRequest("https://oauth2.googleapis.com/token", fields)
        let response = try await transport.send(request, maxBytes: 65_536)
        let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
        guard response.status == 200 else {
            if let code = json?["error"] as? String, code == "invalid_grant" || code == "access_denied" {
                throw .reconnectRequired
            }
            throw .http(status: response.status)
        }
        guard let json, let access = json["access_token"] as? String, !access.isEmpty else {
            throw .badResponse("no access token")
        }
        let seconds = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return Reply(accessToken: access, refreshToken: json["refresh_token"] as? String,
                     expiresAt: now().addingTimeInterval(seconds),
                     scopes: (json["scope"] as? String).map { $0.split(separator: " ").map(String.init) })
    }

    static func formRequest(_ string: String, _ fields: [(String, String)]) throws(YouTubeError) -> URLRequest {
        guard let url = URL(string: string) else { throw .badResponse("bad endpoint") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        request.httpBody = Data(fields.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&").utf8)
        return request
    }
}
