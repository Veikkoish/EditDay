import EditDayCore
import EditDayServices
import Foundation

/// The TikTok inbox facade shared by `eday` and the app.
public struct TikTokPublisher: Sendable {
    let paths: EditDayPaths
    let secrets: Secrets
    let transport: any SocialTransport
    let sleep: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> Date
    let loopbackTimeout: Duration
    /// How long an upload waits for a draft save holding the publish lock (`PublishLock.acquireWaiting`).
    let lockWait: Duration

    static let service = "TikTok"

    init(paths: EditDayPaths, secrets: Secrets, transport: any SocialTransport,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         now: @escaping @Sendable () -> Date = { Date() }, loopbackTimeout: Duration = .seconds(300),
         lockWait: Duration = PublishLock.defaultWait) {
        self.paths = paths; self.secrets = secrets; self.transport = transport
        self.sleep = sleep; self.now = now; self.loopbackTimeout = loopbackTimeout
        self.lockWait = lockWait
    }

    public static func live(paths: EditDayPaths) -> TikTokPublisher {
        TikTokPublisher(paths: paths, secrets: Secrets(paths: paths), transport: URLSessionSocialTransport())
    }

    var keys: PublishKeys { PublishKeys(paths: paths, secrets: secrets) }
    var tokens: SecretFileStore<TikTokToken> { TikTokToken.store(paths: paths) }

    static let notConnected = "TikTok is not connected. Connect first (eday publish tiktok connect)."

    /// Offline: reads files only.
    public func status(projectDir: URL?) -> TikTokStatus {
        var status = TikTokStatus()
        do throws(SocialError) {
            _ = try TikTokOAuth(keys: keys, transport: transport)
        } catch {
            status.keysConfigured = false
            status.setupMessage = error.message
        }
        if let token = tokens.load() {
            status.connected = true
            status.displayName = token.displayName
            status.expired = token.refreshExpiry <= now()
        }
        guard let projectDir else { return status }
        do { status.currentRender = try RenderSource.resolve(projectDir: projectDir, platform: "tiktok").file.path } catch {
            status.renderMessage = error.message
        }
        do {
            let sidecar = try TikTokSidecar.load(projectDir: projectDir)
            status.caption = sidecar.caption
            status.lastAttempt = sidecar.attempt?.state
            status.sentPublishId = sidecar.sent?.publishId
        } catch { status.renderMessage = error.message }
        return status
    }

    /// The sandbox hint for the app, shown before an upload.
    public func sandboxNote() -> String {
        keys.value(for: PublishKeys.tiktokSandboxMessage)
            ?? "If the TikTok app is still in sandbox, the target account must be a sandbox test user."
    }

    public func saveDraft(caption: String, projectDir: URL) throws(PipelineError) {
        do throws(PublishError) {
            let lock = try PublishLock.acquire(projectDir: projectDir, kind: .brief)
            try withExtendedLifetime(lock) { () throws(PublishError) in
                var sidecar = try TikTokSidecar.load(projectDir: projectDir)
                guard sidecar.caption != caption else { return }
                sidecar.caption = caption
                try sidecar.save(projectDir: projectDir)
            }
        } catch { throw .publish(error) }
    }

    /// Signs in through the browser and saves the token. Returns the display name.
    public func connect(openBrowser: @Sendable (URL) -> Void) async throws(PipelineError) -> String {
        do throws(PublishError) {
            let oauth: TikTokOAuth
            do { oauth = try TikTokOAuth(keys: keys, transport: transport) } catch { throw SocialSupport.map(error, service: Self.service) }
            let pkce: PKCE
            do { pkce = try PKCE.make() } catch { throw .invalid(error.message) }
            let verifier = pkce.verifier, state = pkce.state
            let callback = try await SocialSupport.signIn(
                service: Self.service, state: state, path: TikTokOAuth.callbackPath, redirectHost: "127.0.0.1",
                timeout: loopbackTimeout,
                url: { (redirect: String) throws(SocialError) -> URL in
                    try oauth.authorizationURL(verifier: verifier, state: state, redirectURI: redirect)
                }, openBrowser: openBrowser)
            do throws(SocialError) {
                let token = try await oauth.signIn(code: callback.code, verifier: verifier, redirectURI: callback.redirectURI)
                let lock = try await FileLock.acquire(at: TikTokToken.lockFile(paths: paths))
                try withExtendedLifetime(lock) { () throws(SocialError) in try tokens.save(token) }
                return token.displayName
            } catch { throw SocialSupport.map(error, service: Self.service) }
        } catch { throw .publish(error) }
    }

    /// Revokes the sign-in (best effort, refreshing first if it expired), then deletes the token and sessions.
    public func disconnect() async throws(PipelineError) {
        let lockFile = TikTokToken.lockFile(paths: paths)
        if tokens.load() != nil, let oauth = try? TikTokOAuth(keys: keys, transport: transport, now: now),
           let access = try? await oauth.validAccessToken(store: tokens, lockFile: lockFile) {
            try? await oauth.revoke(accessToken: access)
        }
        do throws(SocialError) {
            let lock = try await FileLock.acquire(at: lockFile)
            try withExtendedLifetime(lock) { () throws(SocialError) in try tokens.delete() }
        } catch { throw .publish(SocialSupport.map(error, service: Self.service)) }
        SocialSupport.deleteSessions(paths: paths, folder: TikTokSession.folder)
    }

    // MARK: - Preflight

    static let maxBytes: Int64 = 4_000_000_000
    static let maxDuration: Double = 600

    func preflight(projectDir: URL) throws(PublishError) -> (source: RenderSource, token: TikTokToken) {
        let source = try RenderSource.resolve(projectDir: projectDir, platform: "tiktok")
        let size = SocialSupport.fileSize(source.file)
        guard size > 0 else { throw .invalid("the render file is empty. Render again.") }
        guard size <= Self.maxBytes else {
            throw .invalid("Render is \((size + 999_999) / 1_000_000) MB; TikTok accepts up to 4 GB. Shorten the edit.")
        }
        guard source.duration <= Self.maxDuration else {
            throw .invalid("Render is \(String(format: "%.1f", source.duration)) s; TikTok accepts up to 10 minutes. Shorten the edit.")
        }
        guard let token = tokens.load() else { throw .invalid(Self.notConnected) }
        return (source, token)
    }

    /// The caption to keep as the draft: an explicit one, else the saved one.
    public func resolveDraft(projectDir: URL, caption: String?) throws(PipelineError) -> String {
        do throws(PublishError) {
            if let caption { return caption }
            return try TikTokSidecar.load(projectDir: projectDir).caption ?? ""
        } catch { throw .publish(error) }
    }

    /// Resolves and validates an upload without any network access or writes.
    public func plan(projectDir: URL) throws(PipelineError) -> TikTokUploadPlan {
        do throws(PublishError) {
            let (source, token) = try preflight(projectDir: projectDir)
            let sidecar = try TikTokSidecar.load(projectDir: projectDir)
            let size = SocialSupport.fileSize(source.file)
            return TikTokUploadPlan(
                file: source.file.path, bytes: size, duration: source.duration, version: source.version,
                account: token.displayName.isEmpty ? "unknown account" : token.displayName,
                chunks: TikTokChunkPlan(size: size),
                note: sidecar.sent == nil ? nil : "already sent to the TikTok inbox; --again sends another copy")
        } catch { throw .publish(error) }
    }
}
