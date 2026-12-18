import Foundation

/// Login Kit for Desktop: authorization URL, code exchange, cross-process refresh, revoke.
public struct TikTokOAuth: Sendable {
    public static let scopes = ["user.info.basic", "video.upload"]
    public static let callbackPath = "/callback/"
    static let api = "https://open.tiktokapis.com/v2"
    /// Refresh when less than this remains.
    static let refreshMargin: TimeInterval = 300

    let clientKey: String
    let clientSecret: String
    let transport: any SocialTransport
    let now: @Sendable () -> Date

    public init(keys: PublishKeys, transport: any SocialTransport,
                now: @escaping @Sendable () -> Date = { Date() }) throws(SocialError) {
        clientKey = try keys.require(PublishKeys.tiktokClientKey)
        clientSecret = try keys.require(PublishKeys.tiktokClientSecret)
        self.transport = transport; self.now = now
    }

    public func authorizationURL(verifier: String, state: String, redirectURI: String) throws(SocialError) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.tiktok.com"
        components.path = "/v2/auth/authorize/"
        components.queryItems = [
            .init(name: "client_key", value: clientKey),
            .init(name: "scope", value: Self.scopes.joined(separator: ",")),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "state", value: state),
            .init(name: "response_type", value: "code"),
            .init(name: "code_challenge", value: TikTokPKCE.challenge(for: verifier)),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        guard let url = components.url else { throw .invalid("cannot build the sign-in URL") }
        return url
    }

    /// `code` is already URL-decoded (the loopback receiver decodes the query).
    public func signIn(code: String, verifier: String, redirectURI: String) async throws(SocialError) -> TikTokToken {
        var token = try await self.token([
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirectURI), ("code_verifier", verifier),
        ], old: nil)
        guard Set(Self.scopes).isSubset(of: token.scopes) else {
            throw .setup("Connect TikTok again and allow both permissions (basic profile, upload videos).")
        }
        token.displayName = try await displayName(access: token.access)
        return token
    }

    func refresh(_ old: TikTokToken) async throws(SocialError) -> TikTokToken {
        guard !old.refresh.isEmpty, old.refreshExpiry > now() else { throw .reconnect }
        return try await token([("grant_type", "refresh_token"), ("refresh_token", old.refresh)], old: old)
    }

    /// The stored access token. Refresh tokens rotate, so refreshing holds a cross-process lock, re-reads the file
    /// after getting it, and saves the new pair before anyone uses it.
    /// - Parameter rejected: an access token TikTok just refused; it is replaced even if it has time left.
    public func validAccessToken(store: SecretFileStore<TikTokToken>, lockFile: URL,
                                 rejected: String? = nil) async throws(SocialError) -> String {
        guard let token = store.load() else { throw .reconnect }
        if usable(token, rejected: rejected) { return token.access }
        let lock = try await FileLock.acquire(at: lockFile)
        defer { withExtendedLifetime(lock) {} }
        guard let current = store.load() else { throw .reconnect }
        if usable(current, rejected: rejected) { return current.access }
        // Once the request is out the old refresh token may be dead, so the caller's cancellation must not stop
        // us before the new one is saved. The task keeps the lock until then.
        let task = Task.detached { () -> Result<String, SocialError> in
            defer { withExtendedLifetime(lock) {} }
            do throws(SocialError) {
                let updated = try await refresh(current)
                try Self.retryingOnce { () throws(SocialError) in try store.save(updated) }
                return .success(updated.access)
            } catch { return .failure(error) }
        }
        return try await task.value.get()
    }

    static func retryingOnce(_ save: () throws(SocialError) -> Void) throws(SocialError) {
        do { try save() } catch { try save() }
    }

    private func usable(_ token: TikTokToken, rejected: String?) -> Bool {
        if let rejected, token.access == rejected { return false }
        return token.expiry.timeIntervalSince(now()) >= Self.refreshMargin
    }

    public func revoke(accessToken: String) async throws(SocialError) {
        let request = try form("oauth/revoke/", [("token", accessToken)])
        let response = try await transport.send(request, maxBytes: 65_536)
        guard response.status == 200 else { throw .remote(code: "HTTP \(response.status)") }
    }

    func displayName(access: String) async throws(SocialError) -> String {
        guard let url = URL(string: "\(Self.api)/user/info/?fields=open_id,display_name") else { throw .invalid("bad endpoint") }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let response = try await transport.send(request, maxBytes: 65_536)
        let data = response.json?["data"] as? [String: Any]
        guard response.status == 200, let user = data?["user"] as? [String: Any] else {
            throw .remote(code: "HTTP \(response.status), user info")
        }
        return user["display_name"] as? String ?? ""
    }

    private func form(_ path: String, _ fields: [(String, String)]) throws(SocialError) -> URLRequest {
        let all = [("client_key", clientKey), ("client_secret", clientSecret)] + fields
        do { return try GoogleOAuth.formRequest("\(Self.api)/\(path)", all) } catch { throw .invalid("bad endpoint") }
    }

    private func token(_ fields: [(String, String)], old: TikTokToken?) async throws(SocialError) -> TikTokToken {
        let response = try await transport.send(try form("oauth/token/", fields), maxBytes: 65_536)
        let json = response.json
        if let error = json?["error"] as? String, !error.isEmpty, error != "ok" {
            if ["invalid_grant", "access_denied", "invalid_token"].contains(error) { throw .reconnect }
            throw .remote(code: "HTTP \(response.status), \(SocialError.sanitizedCode(error))")
        }
        guard response.status == 200, let json else { throw .remote(code: "HTTP \(response.status)") }
        guard let access = json["access_token"] as? String, !access.isEmpty else { throw .remote(code: "no access token") }
        // The old refresh token dies with this answer, so a missing new one is an error.
        guard let refresh = json["refresh_token"] as? String, !refresh.isEmpty else { throw .remote(code: "no refresh token") }
        let seconds = (json["expires_in"] as? NSNumber)?.doubleValue ?? 7200
        let refreshSeconds = (json["refresh_expires_in"] as? NSNumber)?.doubleValue
        let scopes = (json["scope"] as? String).map {
            $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return TikTokToken(
            access: access, expiry: now().addingTimeInterval(seconds), refresh: refresh,
            refreshExpiry: refreshSeconds.map { now().addingTimeInterval($0) } ?? old?.refreshExpiry ?? now().addingTimeInterval(180 * 86_400),
            openId: json["open_id"] as? String ?? old?.openId ?? "", displayName: old?.displayName ?? "",
            scopes: scopes ?? old?.scopes ?? Self.scopes)
    }
}
