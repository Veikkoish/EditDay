import EditDayCore
import EditDayServices
import Foundation

extension TikTokPublisher {
    /// Polls of 5 s: up to 2 minutes per run.
    static let pollAttempts = 24
    /// TikTok upload URLs live for an hour; a new one is requested a little before that.
    static let urlLifetime: TimeInterval = 55 * 60
    static let reinitNotice = "The TikTok upload address expired; requesting a new one. TikTok allows 5 unposted uploads per 24 hours, and each new address can use one."

    /// `caption` nil keeps the saved draft. With `dryRun` nothing is sent and the returned status is `DRY_RUN`.
    public func upload(
        projectDir: URL, caption: String? = nil, again: Bool = false, dryRun: Bool = false,
        progress: @escaping @Sendable (SocialProgress) -> Void = { _ in }
    ) async throws(PipelineError) -> TikTokUploadResult {
        let text = try resolveDraft(projectDir: projectDir, caption: caption)
        if dryRun {
            _ = try plan(projectDir: projectDir)
            return TikTokUploadResult(publishId: "", status: "DRY_RUN", caption: text)
        }
        do throws(PublishError) {
            _ = try preflight(projectDir: projectDir)
            let lock = try await PublishLock.acquireWaiting(projectDir: projectDir, timeout: lockWait)
            defer { withExtendedLifetime(lock) {} }
            return try await locked(projectDir: projectDir, caption: text, again: again, progress: progress)
        } catch { throw .publish(error) }
    }

    private struct Job: Sendable {
        var client: TikTokClient
        var openId: String
        var projectDir: URL
        var projectId: String
        var file: URL
        var handle: FileHandle
        var stamp: FileStamp
        var fingerprint: RenderFingerprint
        var caption: String
        var progress: @Sendable (SocialProgress) -> Void
    }

    private func sessions(_ projectId: String) -> SecretFileStore<TikTokSession> {
        TikTokSession.store(paths: paths, projectId: projectId)
    }

    /// Maps a failure; 4xx answers from init or the upload get the sandbox hint.
    private func failure(_ error: SocialError, file: URL, hint: Bool) -> PublishError {
        if hint, case .remote(let code) = error, code.contains("HTTP 4") {
            let message = keys.value(for: PublishKeys.tiktokSandboxMessage)
                ?? "If the TikTok app is still in sandbox, the target account must be a sandbox test user. The render is at \(file.path)."
            return .remote("TikTok: \(error.message). \(message)")
        }
        return SocialSupport.map(error, service: Self.service)
    }

    private func status(_ publishId: String, _ job: Job) async throws(PublishError) -> TikTokPostStatus {
        do { return try await job.client.status(publishId: publishId) } catch { throw SocialSupport.map(error, service: Self.service) }
    }

    /// Caller holds `PublishLock`.
    private func locked(
        projectDir: URL, caption: String, again: Bool, progress: @escaping @Sendable (SocialProgress) -> Void
    ) async throws(PublishError) -> TikTokUploadResult {
        let (source, token) = try preflight(projectDir: projectDir)
        let caption = source.credited(caption)
        let sidecar = try TikTokSidecar.load(projectDir: projectDir)
        if !again, sidecar.sent != nil { throw .socialPublished(Self.sentMessage) }
        let oauth: TikTokOAuth
        do { oauth = try TikTokOAuth(keys: keys, transport: transport, now: now) } catch { throw SocialSupport.map(error, service: Self.service) }
        let store = tokens, lockFile = TikTokToken.lockFile(paths: paths)
        let client = TikTokClient(transport: transport) { (rejected: String?) async throws(SocialError) -> String in
            try await oauth.validAccessToken(store: store, lockFile: lockFile, rejected: rejected)
        }
        let handle = try RenderSource.open(source.file)
        defer { try? handle.close() }
        let stamp = try SocialSupport.stamp(handle)
        let fingerprint = try await SocialSupport.fingerprint(handle, path: source.file.path)
        let job = Job(client: client, openId: token.openId, projectDir: projectDir, projectId: source.projectId,
                      file: source.file, handle: handle, stamp: stamp, fingerprint: fingerprint,
                      caption: caption, progress: progress)

        if let prior = sidecar.attempt, prior.state != .done {
            guard prior.openId == token.openId else {
                throw .invalid("an unfinished upload of this project belongs to another TikTok account. Connect that account and run the upload again.")
            }
            if let result = try await resume(prior, job, again: again) { return result }
        }
        return try await fresh(job)
    }

    /// Settles or continues an unfinished attempt. Nil means a new upload is needed.
    private func resume(_ prior: TikTokAttempt, _ job: Job, again: Bool) async throws(PublishError) -> TikTokUploadResult? {
        // Always ask first, even for a changed file: the draft may have arrived without us hearing.
        let found: TikTokPostStatus?
        do throws(SocialError) {
            found = try await job.client.status(publishId: prior.publishId)
        } catch {
            guard case .remote(let code) = error, code.contains("invalid_publish_id") else {
                throw SocialSupport.map(error, service: Self.service)
            }
            found = nil
        }
        let same = prior.render == job.fingerprint
        guard let found, !found.failed else {
            try? sessions(job.projectId).delete()
            if found == nil { job.progress(.notice(Self.reinitNotice)) }
            return nil
        }
        if found.delivered {
            let result = try finish(prior, status: found.status, job)
            if same { return result }
            guard again else { throw .socialPublished("an earlier render of this project had already reached your TikTok inbox; nothing new was sent (use --again to send this one)") }
            return nil
        }
        guard same else {
            try? sessions(job.projectId).delete()
            return nil
        }
        if prior.state == .processing || found.status != "PROCESSING_UPLOAD" || found.uploadedBytes >= job.fingerprint.size {
            return try await poll(prior, job)
        }
        guard let session = sessions(job.projectId).load(), session.publishId == prior.publishId,
              session.plan == TikTokChunkPlan(size: job.stamp.size),
              now().timeIntervalSince(session.initAt) < Self.urlLifetime else {
            try? sessions(job.projectId).delete()
            job.progress(.notice(Self.reinitNotice))
            return nil
        }
        return try await send(prior, session, from: session.plan.chunk(containing: found.uploadedBytes), job, mayReinit: true)
    }

    private func fresh(_ job: Job, mayReinit: Bool = true) async throws(PublishError) -> TikTokUploadResult {
        let plan = TikTokChunkPlan(size: job.stamp.size)
        try SocialSupport.verify(job.stamp, handle: job.handle, path: job.file.path)
        let opened: (publishId: String, url: TikTokUploadURL)
        do { opened = try await job.client.initUpload(plan) } catch { throw failure(error, file: job.file, hint: true) }
        let session = TikTokSession(publishId: opened.publishId, url: opened.url, initAt: now(), plan: plan)
        do { try sessions(job.projectId).save(session) } catch { throw SocialSupport.map(error, service: Self.service) }
        let attempt = TikTokAttempt(state: .uploading, render: job.fingerprint, started: now(),
                                    publishId: opened.publishId, openId: job.openId)
        // Session and sidecar are durable before the first byte leaves.
        try record(attempt, job)
        return try await send(attempt, session, from: 0, job, mayReinit: mayReinit)
    }

    private func send(_ prior: TikTokAttempt, _ session: TikTokSession, from first: Int, _ job: Job,
                      mayReinit: Bool) async throws(PublishError) -> TikTokUploadResult {
        let plan = session.plan
        var index = first
        var rewinds = 0
        while index < plan.count {
            if Task.isCancelled { throw .cancelled }
            if now().timeIntervalSince(session.initAt) >= Self.urlLifetime {
                return try await reinit(prior, job, allowed: mayReinit)
            }
            job.progress(.uploading(Double(plan.range(index).lowerBound) / Double(plan.size)))
            try SocialSupport.verify(job.stamp, handle: job.handle, path: job.file.path)
            let code: Int
            do { code = try await job.client.put(session.url, file: job.handle, plan: plan, index: index) } catch {
                throw SocialSupport.map(error, service: Self.service)
            }
            try SocialSupport.verify(job.stamp, handle: job.handle, path: job.file.path)
            switch code {
            case 206:
                guard index < plan.count - 1 else { index = plan.count; break }
                index += 1
            case 201:
                index = plan.count
            case 416:
                rewinds += 1
                guard rewinds <= 3 else { throw failure(.remote(code: "upload HTTP 416"), file: job.file, hint: true) }
                let found = try await status(prior.publishId, job)
                if found.delivered { return try finish(prior, status: found.status, job) }
                if found.uploadedBytes >= plan.size { index = plan.count } else { index = plan.chunk(containing: found.uploadedBytes) }
            case 403:
                return try await reinit(prior, job, allowed: mayReinit)
            default:
                throw failure(.remote(code: "upload HTTP \(code)"), file: job.file, hint: true)
            }
        }
        job.progress(.uploading(1))
        var attempt = prior
        attempt.state = .processing
        try record(attempt, job)
        return try await poll(attempt, job)
    }

    /// A new init, but only after TikTok confirms the old upload did not arrive.
    private func reinit(_ prior: TikTokAttempt, _ job: Job, allowed: Bool) async throws(PublishError) -> TikTokUploadResult {
        let found = try await status(prior.publishId, job)
        if found.delivered { return try finish(prior, status: found.status, job) }
        if found.uploadedBytes >= job.fingerprint.size { return try await poll(prior, job) }
        try? sessions(job.projectId).delete()
        guard allowed else {
            throw failure(.remote(code: "upload HTTP 403"), file: job.file, hint: true)
        }
        job.progress(.notice(Self.reinitNotice))
        return try await fresh(job, mayReinit: false)
    }

    private func poll(_ attempt: TikTokAttempt, _ job: Job) async throws(PublishError) -> TikTokUploadResult {
        job.progress(.processing)
        for index in 0..<Self.pollAttempts {
            if index > 0 {
                do { try await sleep(.seconds(5)) } catch { throw .cancelled }
            }
            let found = try await status(attempt.publishId, job)
            if found.delivered { return try finish(attempt, status: found.status, job) }
            if found.failed {
                try? sessions(job.projectId).delete()
                let reason = found.failReason.isEmpty ? "" : " (\(found.failReason))"
                throw .remote("TikTok could not process the video\(reason). Nothing reached your inbox.")
            }
        }
        var waiting = attempt
        waiting.state = .processing
        try record(waiting, job)
        throw .remote("TikTok is still processing the video. Run the upload again to check on it.")
    }

    /// Records the delivered draft at once, then drops the session and logs a $0 ledger line.
    private func finish(_ prior: TikTokAttempt, status: String, _ job: Job) throws(PublishError) -> TikTokUploadResult {
        var attempt = prior
        attempt.state = .done
        attempt.status = status
        attempt.finished = now()
        var sidecar = try TikTokSidecar.load(projectDir: job.projectDir)
        sidecar.caption = job.caption
        sidecar.attempt = attempt
        sidecar.sent = attempt
        try sidecar.save(projectDir: job.projectDir)
        try? sessions(job.projectId).delete()
        SocialSupport.ledger(paths: paths, projectId: job.projectId, service: "tiktok", operation: "inbox")
        return TikTokUploadResult(publishId: attempt.publishId, status: status, caption: job.caption)
    }

    private func record(_ attempt: TikTokAttempt, _ job: Job) throws(PublishError) {
        var sidecar = try TikTokSidecar.load(projectDir: job.projectDir)
        sidecar.caption = job.caption
        sidecar.attempt = attempt
        try sidecar.save(projectDir: job.projectDir)
    }

    static let sentMessage = "this project was already sent to your TikTok inbox (use --again to send another copy)"
}
