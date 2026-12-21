import EditDayCore
import EditDayServices
import Foundation

public struct YouTubeStatus: Codable, Sendable, Equatable {
    public struct Upload: Codable, Sendable, Equatable {
        public var state: YouTubeUploadRecord.State
        public var videoId: String?
        public var url: String?
        public var studioURL: String?
        public var privacy: String?
        public var channel: String?

        public init(state: YouTubeUploadRecord.State, videoId: String? = nil, url: String? = nil,
                    studioURL: String? = nil, privacy: String? = nil, channel: String? = nil) {
            self.state = state; self.videoId = videoId; self.url = url
            self.studioURL = studioURL; self.privacy = privacy; self.channel = channel
        }
    }

    public var clientConfigured: Bool
    public var setupMessage: String?
    public var connected: Bool
    public var channelTitle: String?
    public var currentRender: String?
    public var renderMessage: String?
    public var lastUpload: Upload?

    public init(clientConfigured: Bool, setupMessage: String? = nil, connected: Bool, channelTitle: String? = nil,
                currentRender: String? = nil, renderMessage: String? = nil, lastUpload: Upload? = nil) {
        self.clientConfigured = clientConfigured; self.setupMessage = setupMessage
        self.connected = connected; self.channelTitle = channelTitle
        self.currentRender = currentRender; self.renderMessage = renderMessage; self.lastUpload = lastUpload
    }

    public var humanLines: [String] {
        var lines: [String] = []
        lines.append("client: \(setupMessage ?? "configured")")
        lines.append(connected ? "connected as \(channelTitle ?? "unknown channel")" : "not connected (eday publish youtube connect)")
        if let currentRender { lines.append("render: \(currentRender)") }
        if let renderMessage { lines.append("render: \(renderMessage)") }
        if let lastUpload {
            if let url = lastUpload.url {
                lines.append("published: \(url) (\(lastUpload.privacy ?? "privacy unknown"))")
                if let studio = lastUpload.studioURL { lines.append("studio: \(studio)") }
            } else {
                lines.append("upload interrupted; run it again to resume")
            }
        }
        return lines
    }
}

public struct YouTubeUploadResult: Codable, Sendable, Equatable {
    public var videoId: String
    public var url: String
    public var studioURL: String
    /// The privacy YouTube returned (the requested one if it returned none).
    public var privacy: String
    public var channel: String

    public var humanLines: [String] {
        ["published \(url)", "studio: \(studioURL)", "privacy: \(privacy)", "channel: \(channel)"]
    }
}

/// What `upload --dry-run` prints.
public struct YouTubeUploadPlan: Codable, Sendable, Equatable {
    public var file: String
    public var bytes: Int64
    public var version: Int
    public var title: String
    public var privacy: YouTubePrivacy
    public var alreadyPublished: String?

    public var humanLines: [String] {
        var lines = ["would upload \(file)", "v\(version), \(bytes / 1_048_576) MB", "title: \(title)", "privacy: \(privacy.rawValue)"]
        if let alreadyPublished { lines.append("note: already published at \(alreadyPublished); --again uploads another copy") }
        return lines
    }
}

/// The publishing facade shared by `eday` and the app.
public struct YouTubePublisher: Sendable {
    let paths: EditDayPaths
    let secrets: Secrets
    let transport: any GoogleTransport
    let chunkSize: Int
    let sleep: @Sendable (Duration) async throws -> Void
    let loopbackTimeout: Duration

    init(paths: EditDayPaths, secrets: Secrets, transport: any GoogleTransport, chunkSize: Int = 8 * 1024 * 1024,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         loopbackTimeout: Duration = .seconds(300)) {
        self.paths = paths; self.secrets = secrets; self.transport = transport
        self.chunkSize = chunkSize; self.sleep = sleep; self.loopbackTimeout = loopbackTimeout
    }

    public static func live(paths: EditDayPaths) -> YouTubePublisher {
        YouTubePublisher(paths: paths, secrets: Secrets(paths: paths), transport: URLSessionGoogleTransport())
    }

    public static func url(videoId: String) -> String { "https://youtu.be/\(videoId)" }
    public static func studioURL(videoId: String) -> String { "https://studio.youtube.com/video/\(videoId)/edit" }

    private var tokens: TokenStore { TokenStore(paths: paths) }
    private var sessions: SessionStore { SessionStore(paths: paths) }

    /// Offline: reads files only.
    public func status(projectDir: URL?) -> YouTubeStatus {
        var status = YouTubeStatus(clientConfigured: true, connected: false)
        do { _ = try GoogleClientConfig.load(paths: paths, secrets: secrets) } catch {
            status.clientConfigured = false
            status.setupMessage = error.message
        }
        if let token = tokens.load() {
            status.connected = true
            status.channelTitle = token.channelTitle
        }
        guard let projectDir else { return status }
        do { status.currentRender = try RenderSource.resolve(projectDir: projectDir, platform: "youtube").file.path } catch {
            status.renderMessage = error.message
        }
        do {
            let record = try PublishRecord.load(projectDir: projectDir)
            if let upload = record.youtube.published ?? record.youtube.upload {
                status.lastUpload = .init(
                    state: upload.state, videoId: upload.videoId, url: upload.videoId.map(Self.url),
                    studioURL: upload.videoId.map(Self.studioURL), privacy: upload.privacy, channel: upload.channel)
            }
        } catch { status.renderMessage = error.message }
        return status
    }

    public func drafts(projectDir: URL) -> PublishDrafts? {
        (try? PublishRecord.load(projectDir: projectDir))?.drafts
    }

    public func saveDrafts(_ drafts: PublishDrafts, projectDir: URL) throws(PipelineError) {
        do throws(PublishError) {
            let lock = try PublishLock.acquire(projectDir: projectDir, kind: .brief)
            try withExtendedLifetime(lock) { () throws(PublishError) in
                var record = try PublishRecord.load(projectDir: projectDir)
                guard record.drafts != drafts else { return }
                record.drafts = drafts
                try record.save(projectDir: projectDir)
            }
        } catch { throw .publish(error) }
    }

    /// Signs in through the browser and saves the token. Returns the channel title.
    public func connect(openBrowser: @Sendable (URL) -> Void) async throws(PipelineError) -> String {
        do throws(YouTubeError) {
            let config = try GoogleClientConfig.load(paths: paths, secrets: secrets)
            let oauth = GoogleOAuth(config: config, transport: transport)
            let pkce = try PKCE.make()
            let receiver = try LoopbackReceiver(state: pkce.state)
            try await receiver.start()
            defer { receiver.cancel() }
            let redirect = receiver.redirectURI
            openBrowser(try oauth.authorizationURL(pkce: pkce, redirectURI: redirect))
            let code = try await receiver.waitForCode(timeout: loopbackTimeout)
            var token = try await oauth.exchange(code: code, verifier: pkce.verifier, redirectURI: redirect)
            guard Set(GoogleOAuth.scopes).isSubset(of: token.scopes) else {
                throw YouTubeError.setup("Reconnect YouTube and allow both permissions (upload videos, view your channel).")
            }
            let access = token.accessToken
            let channel = try await YouTubeClient(transport: transport) { _ in access }.channel()
            token.channelId = channel.id
            token.channelTitle = channel.title
            try tokens.save(token)
            return channel.title
        } catch {
            throw .publish(PublishError.from(error))
        }
    }

    /// Revokes the sign-in (best effort), then deletes the token. Upload sessions stay: they are what tells a
    /// later run whether an interrupted upload already created a video.
    public func disconnect() async throws(PipelineError) {
        if let token = tokens.load(), let config = try? GoogleClientConfig.load(paths: paths, secrets: secrets) {
            try? await GoogleOAuth(config: config, transport: transport).revoke(token)
        }
        do { try tokens.delete() } catch { throw .publish(.from(error)) }
    }

    static func validate(title: String, description: String) throws(PublishError) {
        let count = title.unicodeScalars.count
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, count <= 100 else {
            throw .invalid("the title must be 1-100 characters (it has \(count))")
        }
        guard description.utf8.count <= 5000 else {
            throw .invalid("the description must be at most 5000 bytes (it has \(description.utf8.count))")
        }
        guard !title.contains(where: { "<>".contains($0) }), !description.contains(where: { "<>".contains($0) }) else {
            throw .invalid("YouTube does not allow < or > in the title or description")
        }
    }

    /// Fills missing fields from the saved drafts.
    public func resolveDrafts(projectDir: URL, title: String?, description: String?,
                              privacy: YouTubePrivacy?) throws(PipelineError) -> PublishDrafts {
        let saved: PublishDrafts?
        do { saved = try PublishRecord.load(projectDir: projectDir).drafts } catch { throw .publish(error) }
        guard let title = title ?? saved.map(\.title).flatMap({ $0.isEmpty ? nil : $0 }) else {
            throw .publish(.invalid("no title: pass --title"))
        }
        // Privacy is never taken from a draft here: without an explicit choice it is private.
        return PublishDrafts(title: title, description: description ?? saved?.description ?? "", privacy: privacy ?? .private)
    }

    /// Resolves and validates an upload without any network access or writes.
    public func plan(projectDir: URL, drafts: PublishDrafts) throws(PipelineError) -> YouTubeUploadPlan {
        do throws(PublishError) {
            let source = try RenderSource.resolve(projectDir: projectDir, platform: "youtube")
            try Self.validate(title: drafts.title, description: source.credited(drafts.description))
            let record = try PublishRecord.load(projectDir: projectDir)
            let size = ((try? FileManager.default.attributesOfItem(atPath: source.file.path))?[.size] as? NSNumber)?.int64Value ?? 0
            return YouTubeUploadPlan(file: source.file.path, bytes: size, version: source.version, title: drafts.title,
                                     privacy: drafts.privacy,
                                     alreadyPublished: record.youtube.published?.videoId.map(Self.url))
        } catch { throw .publish(error) }
    }

    public func upload(
        projectDir: URL, drafts: PublishDrafts, again: Bool = false,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws(PipelineError) -> YouTubeUploadResult {
        do throws(PublishError) {
            let lock = try await PublishLock.acquireWaiting(projectDir: projectDir)
            defer { withExtendedLifetime(lock) {} }
            return try await locked(projectDir: projectDir, drafts: drafts, again: again, progress: progress)
        } catch { throw .publish(error) }
    }

    private struct Pending: Sendable {
        var uri: YouTubeSessionURI
        var offset: Int64
        var started: Date
    }

    private enum Prior: Sendable {
        case none
        case resume(Pending)
        case finished(YouTubeUploadResult)
    }

    /// Caller holds `PublishLock`.
    private func locked(
        projectDir: URL, drafts: PublishDrafts, again: Bool, progress: @escaping @Sendable (Double) -> Void
    ) async throws(PublishError) -> YouTubeUploadResult {
        let source = try RenderSource.resolve(projectDir: projectDir, platform: "youtube")
        var drafts = drafts
        drafts.description = source.credited(drafts.description)
        try Self.validate(title: drafts.title, description: drafts.description)
        let record = try PublishRecord.load(projectDir: projectDir)
        if !again, let id = record.youtube.published?.videoId { throw .alreadyPublished(url: Self.url(videoId: id)) }
        if !again, record.youtube.upload?.state == .uploading, sessions.load(projectId: source.projectId) == nil {
            throw .unknownOutcome
        }

        let config: GoogleClientConfig
        do { config = try GoogleClientConfig.load(paths: paths, secrets: secrets) } catch { throw .from(error) }
        guard let token = tokens.load() else {
            throw .invalid("YouTube is not connected. Connect first (eday publish youtube connect).")
        }
        let oauth = GoogleOAuth(config: config, transport: transport)
        let store = tokens
        let client = YouTubeClient(transport: transport, chunkSize: chunkSize, sleep: sleep) { (force: Bool) async throws(YouTubeError) -> String in
            try await oauth.validAccessToken(store: store, force: force)
        }
        let channel = token.channelTitle ?? ""
        // One handle for hashing and uploading, stamped before the first read.
        let handle = try RenderSource.open(source.file)
        defer { try? handle.close() }
        let stamp: FileStamp
        do { stamp = try FileStamp(handle: handle) } catch { throw .from(error) }
        let fingerprint = try await Self.fingerprint(handle, path: source.file.path)
        let id = source.projectId

        let pending: Pending
        switch try await prior(client, projectId: id, projectDir: projectDir, fingerprint: fingerprint,
                               drafts: drafts, again: again, channel: channel) {
        case .finished(let result): return result
        case .resume(let found): pending = found
        case .none: pending = try await start(client, projectId: id, fingerprint: fingerprint, drafts: drafts)
        }
        // Both records are durable before the first byte leaves.
        var uploading = try PublishRecord.load(projectDir: projectDir)
        uploading.drafts = drafts
        uploading.youtube.upload = YouTubeUploadRecord(state: .uploading, render: fingerprint, started: pending.started)
        try uploading.save(projectDir: projectDir)

        let video = try await send(client, pending, file: source.file, handle: handle, stamp: stamp, projectId: id, progress: progress)
        return try finish(video, render: fingerprint, started: pending.started, requested: drafts.privacy,
                          channel: channel, projectDir: projectDir, projectId: id)
    }

    /// What an earlier, interrupted run left behind.
    private func prior(
        _ client: YouTubeClient, projectId: String, projectDir: URL, fingerprint: RenderFingerprint,
        drafts: PublishDrafts, again: Bool, channel: String
    ) async throws(PublishError) -> Prior {
        guard let entry = sessions.load(projectId: projectId) else { return .none }
        // Always ask first, even for a changed file: the old session may have finished without us hearing.
        let status: YouTubeUploadStatus
        do { status = try await client.queryUpload(entry.uri, fileSize: entry.render.size) } catch { throw .from(error) }
        switch status {
        case .done(let video):
            let record = try PublishRecord.load(projectDir: projectDir)
            if record.youtube.published?.videoId == video.id {
                sessions.delete(projectId: projectId)
                return .none
            }
            let result = try finish(video, render: entry.render, started: entry.started, requested: entry.privacy,
                                    channel: channel, projectDir: projectDir, projectId: projectId)
            let sameRequest = entry.title == drafts.title && entry.description == drafts.description
                && entry.privacy == drafts.privacy
            if entry.render == fingerprint, sameRequest { return .finished(result) }
            if !again {
                if !sameRequest { throw .publishedDifferently(privacy: result.privacy, studioURL: result.studioURL) }
                throw .alreadyPublished(url: result.url)
            }
            return .none
        case .incomplete(let next):
            if entry.render == fingerprint, entry.title == drafts.title, entry.description == drafts.description,
               entry.privacy == drafts.privacy {
                return .resume(Pending(uri: entry.uri, offset: next, started: entry.started))
            }
            // Known to be unfinished, so there is no video to lose track of.
            var record = try PublishRecord.load(projectDir: projectDir)
            record.youtube.upload = record.youtube.published
            try record.save(projectDir: projectDir)
            sessions.delete(projectId: projectId)
            return .none
        case .expired:
            sessions.delete(projectId: projectId)
            return .none
        }
    }

    private func start(
        _ client: YouTubeClient, projectId: String, fingerprint: RenderFingerprint, drafts: PublishDrafts
    ) async throws(PublishError) -> Pending {
        let uri: YouTubeSessionURI
        do {
            uri = try await client.startUpload(
                YouTubeVideoMetadata(title: drafts.title, description: drafts.description, privacy: drafts.privacy.rawValue),
                fileSize: fingerprint.size)
        } catch { throw .from(error) }
        let started = Date()
        try sessions.save(.init(uri: uri, render: fingerprint, title: drafts.title, description: drafts.description,
                                privacy: drafts.privacy, started: started), projectId: projectId)
        return Pending(uri: uri, offset: 0, started: started)
    }

    private func send(
        _ client: YouTubeClient, _ pending: Pending, file: URL, handle: FileHandle, stamp: FileStamp, projectId: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws(PublishError) -> YouTubeUploadedVideo {
        let path = file.path
        do {
            return try await client.uploadChunks(
                pending.uri, file: handle, fileSize: stamp.size, from: pending.offset,
                verify: { () throws(YouTubeError) in try stamp.verify(handle: handle, path: path) }, progress: progress)
        } catch {
            if error == .sessionExpired { sessions.delete(projectId: projectId) }
            throw .from(error)
        }
    }

    /// Records the finished video at once, then drops the session and logs a $0 ledger line.
    private func finish(
        _ video: YouTubeUploadedVideo, render: RenderFingerprint, started: Date, requested: YouTubePrivacy,
        channel: String, projectDir: URL, projectId: String
    ) throws(PublishError) -> YouTubeUploadResult {
        var record = try PublishRecord.load(projectDir: projectDir)
        let privacy = video.privacy ?? requested.rawValue
        let done = YouTubeUploadRecord(state: .done, render: render, started: started, finished: Date(),
                                       videoId: video.id, privacy: privacy, channel: channel)
        record.youtube.upload = done
        record.youtube.published = done
        try record.save(projectDir: projectDir)
        sessions.delete(projectId: projectId)
        if let config = try? Config.load(paths: paths), let pricing = try? Pricing.bundled() {
            try? UsageLedger(paths: paths, config: config, pricing: pricing).record(UsageEntry(
                project: projectId, service: "youtube", operation: "upload", units: 1, unit: "video", estCostUSD: 0))
        }
        return YouTubeUploadResult(videoId: video.id, url: Self.url(videoId: video.id),
                                   studioURL: Self.studioURL(videoId: video.id), privacy: privacy, channel: channel)
    }

    private static func fingerprint(_ handle: FileHandle, path: String) async throws(PublishError) -> RenderFingerprint {
        let task = Task.detached { () -> Result<RenderFingerprint, PublishError> in
            do throws(PublishError) { return .success(try RenderSource.fingerprint(handle, path: path)) } catch { return .failure(error) }
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return try result.get()
    }
}
