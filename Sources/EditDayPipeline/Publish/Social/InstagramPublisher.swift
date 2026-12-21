import EditDayCore
import EditDayServices
import Foundation

/// The Instagram Reels facade shared by `eday` and the app.
public struct InstagramPublisher: Sendable {
    let paths: EditDayPaths
    let secrets: Secrets
    let transport: any SocialTransport
    let sleep: @Sendable (Duration) async throws -> Void
    let loopbackTimeout: Duration

    static let service = "Instagram"

    init(paths: EditDayPaths, secrets: Secrets, transport: any SocialTransport,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         loopbackTimeout: Duration = .seconds(300)) {
        self.paths = paths; self.secrets = secrets; self.transport = transport
        self.sleep = sleep; self.loopbackTimeout = loopbackTimeout
    }

    public static func live(paths: EditDayPaths) -> InstagramPublisher {
        InstagramPublisher(paths: paths, secrets: Secrets(paths: paths), transport: URLSessionSocialTransport())
    }

    var keys: PublishKeys { PublishKeys(paths: paths, secrets: secrets) }
    var tokens: SecretFileStore<InstagramToken> { InstagramToken.store(paths: paths) }

    /// Offline: reads files only.
    public func status(projectDir: URL?) -> InstagramStatus {
        var status = InstagramStatus()
        do throws(SocialError) {
            _ = try MetaOAuth(keys: keys, transport: transport)
        } catch {
            status.keysConfigured = false
            status.setupMessage = error.message
        }
        if let token = tokens.load() {
            status.connected = true
            status.account = token.selected?.username
            status.accounts = token.accounts.map(\.username)
            status.daysLeft = token.daysLeft()
            status.expired = token.expiresAt <= Date()
        }
        guard let projectDir else { return status }
        do { status.currentRender = try RenderSource.resolve(projectDir: projectDir, platform: "instagram").file.path } catch {
            status.renderMessage = error.message
        }
        do {
            let sidecar = try InstagramSidecar.load(projectDir: projectDir)
            status.caption = sidecar.caption
            status.shareToFeed = sidecar.shareToFeed
            status.lastAttempt = sidecar.attempt?.state
            status.attemptAccount = sidecar.attempt?.account
            if let posted = sidecar.published {
                status.postedAccount = posted.account
                status.mediaId = posted.mediaId
                status.permalink = posted.permalink
            }
        } catch { status.renderMessage = error.message }
        return status
    }

    public func saveDraft(caption: String, shareToFeed: Bool, projectDir: URL) throws(PipelineError) {
        do throws(PublishError) {
            let lock = try PublishLock.acquire(projectDir: projectDir, kind: .brief)
            try withExtendedLifetime(lock) { () throws(PublishError) in
                var sidecar = try InstagramSidecar.load(projectDir: projectDir)
                guard sidecar.caption != caption || sidecar.shareToFeed != shareToFeed else { return }
                sidecar.caption = caption
                sidecar.shareToFeed = shareToFeed
                try sidecar.save(projectDir: projectDir)
            }
        } catch { throw .publish(error) }
    }

    /// Signs in through the browser (skipped when `account` is given and the saved sign-in is still valid) and
    /// selects the account. Returns the selected username.
    public func connect(account: String? = nil, openBrowser: @Sendable (URL) -> Void) async throws(PipelineError) -> String {
        do throws(PublishError) {
            if let account, let saved = tokens.load(), saved.expiresAt > Date() {
                return try select(account, in: saved)
            }
            let oauth: MetaOAuth
            do { oauth = try MetaOAuth(keys: keys, transport: transport) } catch { throw SocialSupport.map(error, service: Self.service) }
            let state: String
            do { state = try PKCE.make().state } catch { throw .invalid(error.message) }
            let callback = try await SocialSupport.signIn(
                service: Self.service, state: state, port: MetaOAuth.port, path: MetaOAuth.callbackPath,
                redirectHost: MetaOAuth.redirectHost, timeout: loopbackTimeout,
                url: { (redirect: String) throws(SocialError) -> URL in
                    guard redirect == MetaOAuth.redirectURI else { throw .invalid("unexpected sign-in redirect address") }
                    return try oauth.dialogURL(state: state)
                }, openBrowser: openBrowser)
            let token: InstagramToken
            do {
                token = try await oauth.signIn(code: callback.code)
                try tokens.save(token)
            } catch { throw SocialSupport.map(error, service: Self.service) }
            guard !token.accounts.isEmpty else {
                throw .invalid("Signed in, but none of your Facebook Pages has a linked Instagram Business or Creator account. Link one and connect again.")
            }
            if let account { return try select(account, in: token) }
            guard let selected = token.selected else {
                throw .invalid("Several Instagram accounts are available: \(Self.list(token)). Choose one with `eday publish instagram connect --account <username>`.")
            }
            return selected.username
        } catch { throw .publish(error) }
    }

    public func selectAccount(_ username: String) throws(PipelineError) {
        do throws(PublishError) {
            guard let token = tokens.load() else { throw .invalid(Self.notConnected) }
            _ = try select(username, in: token)
        } catch { throw .publish(error) }
    }

    private func select(_ username: String, in token: InstagramToken) throws(PublishError) -> String {
        let wanted = Self.normalized(username)
        guard let account = token.accounts.first(where: { $0.username.lowercased() == wanted }) else {
            throw .invalid("no connected Instagram account @\(wanted). Available: \(Self.list(token))")
        }
        var updated = token
        updated.selectedUserId = account.igUserId
        do { try tokens.save(updated) } catch { throw SocialSupport.map(error, service: Self.service) }
        return account.username
    }

    /// Revokes the sign-in (best effort), then deletes the token and the upload sessions. Attempt state stays in
    /// each project's sidecar, so an unknown outcome still blocks a second post.
    public func disconnect() async throws(PipelineError) {
        if let token = tokens.load(), let oauth = try? MetaOAuth(keys: keys, transport: transport) {
            try? await oauth.revoke(userToken: token.userToken)
        }
        do { try tokens.delete() } catch { throw .publish(SocialSupport.map(error, service: Self.service)) }
        SocialSupport.deleteSessions(paths: paths, folder: InstagramSession.folder)
    }

    static let notConnected = "Instagram is not connected. Connect first (eday publish instagram connect)."

    static func normalized(_ username: String) -> String {
        let trimmed = username.trimmingCharacters(in: .whitespaces).lowercased()
        return trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
    }

    static func list(_ token: InstagramToken) -> String {
        token.accounts.isEmpty ? "none" : token.accounts.map { "@\($0.username)" }.joined(separator: ", ")
    }

    // MARK: - Preflight

    static let maxBytes: Int64 = 300_000_000

    static func validate(caption: String) throws(PublishError) {
        guard caption.count <= 2200 else {
            throw .invalid("the caption must be at most 2200 characters (it has \(caption.count))")
        }
        let hashtags = caption.filter { $0 == "#" || $0 == "＃" }.count
        guard hashtags <= 30 else { throw .invalid("Instagram allows at most 30 hashtags (the caption has \(hashtags))") }
        let mentions = caption.filter { $0 == "@" }.count
        guard mentions <= 20 else { throw .invalid("Instagram allows at most 20 @mentions (the caption has \(mentions))") }
    }

    /// Everything that can be checked without the network. Returns the render and the selected account.
    func preflight(projectDir: URL, caption: String, confirmAccount: String?)
        throws(PublishError) -> (source: RenderSource, token: InstagramToken, account: InstagramAccount) {
        let source = try RenderSource.resolve(projectDir: projectDir, platform: "instagram")
        let size = SocialSupport.fileSize(source.file)
        guard size <= Self.maxBytes else {
            let megabytes = (size + 999_999) / 1_000_000
            throw .invalid("Render is \(megabytes) MB; Instagram accepts up to 300 MB. Shorten the edit; transcoding is not available yet.")
        }
        guard source.duration >= 3, source.duration <= 900 else {
            throw .invalid("Render is \(String(format: "%.1f", source.duration)) s; Instagram Reels must be between 3 seconds and 15 minutes.")
        }
        try Self.validate(caption: source.credited(caption))
        guard let token = tokens.load() else { throw .invalid(Self.notConnected) }
        guard token.expiresAt > Date() else {
            throw .socialReconnect("The Instagram sign-in has expired. Connect again (eday publish instagram connect).")
        }
        guard let account = token.selected else {
            throw .invalid("No Instagram account is selected. Choose one: eday publish instagram connect --account <username> (\(Self.list(token)))")
        }
        guard let confirmAccount, Self.normalized(confirmAccount) == account.username.lowercased() else {
            throw .invalid("Reels are public immediately. To post to @\(account.username), pass --confirm-account \(account.username)")
        }
        return (source, token, account)
    }

    /// Resolves and validates a post without any network access or writes.
    public func plan(projectDir: URL, caption: String, shareToFeed: Bool, confirmAccount: String?) throws(PipelineError) -> InstagramUploadPlan {
        do throws(PublishError) {
            let (source, _, account) = try preflight(projectDir: projectDir, caption: caption, confirmAccount: confirmAccount)
            let sidecar = try InstagramSidecar.load(projectDir: projectDir)
            var note: String?
            if sidecar.attempt?.mayHavePosted == true {
                note = Self.unknownMessage(sidecar.attempt?.account ?? account.username)
            } else if let posted = sidecar.published {
                note = "already posted to @\(posted.account); --again posts another copy"
            }
            return InstagramUploadPlan(file: source.file.path, bytes: SocialSupport.fileSize(source.file), duration: source.duration,
                                       version: source.version, account: account.username, shareToFeed: shareToFeed,
                                       captionLength: source.credited(caption).count, note: note)
        } catch { throw .publish(error) }
    }

    /// The caption and feed setting to use: explicit values, else the saved draft.
    public func resolveDraft(projectDir: URL, caption: String?) throws(PipelineError) -> String {
        do throws(PublishError) {
            if let caption { return caption }
            return try InstagramSidecar.load(projectDir: projectDir).caption ?? ""
        } catch { throw .publish(error) }
    }

    static func unknownMessage(_ username: String) -> String {
        "Instagram may already have posted this. Check @\(username), then rerun with `--retry-publish`"
    }
}
