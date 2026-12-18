import EditDayCore
import EditDayServices
import Foundation

/// The upload flow. Order: container, session, bytes, processing, `publishAttempted`, `media_publish`, `done`.
extension InstagramPublisher {
    /// Polls of 15 s: up to 10 minutes per run.
    static let pollAttempts = 40

    public func upload(
        projectDir: URL, caption: String, shareToFeed: Bool = true, confirmAccount: String?,
        again: Bool = false, retryPublish: Bool = false, dryRun: Bool = false,
        progress: @escaping @Sendable (SocialProgress) -> Void = { _ in }
    ) async throws(PipelineError) -> InstagramUploadResult {
        if dryRun {
            let plan = try plan(projectDir: projectDir, caption: caption, shareToFeed: shareToFeed, confirmAccount: confirmAccount)
            return InstagramUploadResult(account: plan.account)
        }
        do throws(PublishError) {
            _ = try preflight(projectDir: projectDir, caption: caption, confirmAccount: confirmAccount)
            let lock = try await PublishLock.acquireWaiting(projectDir: projectDir)
            defer { withExtendedLifetime(lock) {} }
            return try await locked(projectDir: projectDir, caption: caption, shareToFeed: shareToFeed,
                                    confirmAccount: confirmAccount, again: again, retryPublish: retryPublish, progress: progress)
        } catch { throw .publish(error) }
    }

    /// What one run works with.
    private struct Job: Sendable {
        var client: InstagramClient
        var account: InstagramAccount
        var projectDir: URL
        var projectId: String
        var file: URL
        var handle: FileHandle
        var stamp: FileStamp
        var fingerprint: RenderFingerprint
        var caption: String
        var shareToFeed: Bool
        var progress: @Sendable (SocialProgress) -> Void
    }

    private func sessions(_ projectId: String) -> SecretFileStore<InstagramSession> {
        InstagramSession.store(paths: paths, projectId: projectId)
    }

    private func remote<T: Sendable>(_ body: () async throws(SocialError) -> T) async throws(PublishError) -> T {
        do { return try await body() } catch { throw SocialSupport.map(error, service: Self.service) }
    }

    /// Caller holds `PublishLock`.
    private func locked(
        projectDir: URL, caption: String, shareToFeed: Bool, confirmAccount: String?, again: Bool, retryPublish: Bool,
        progress: @escaping @Sendable (SocialProgress) -> Void
    ) async throws(PublishError) -> InstagramUploadResult {
        let (source, token, account) = try preflight(projectDir: projectDir, caption: caption, confirmAccount: confirmAccount)
        let caption = source.credited(caption)
        var sidecar = try InstagramSidecar.load(projectDir: projectDir)
        let prior = sidecar.attempt
        if !again, prior?.mayHavePosted != true, let posted = sidecar.published {
            throw .socialPublished(Self.postedMessage(posted))
        }
        let secret: String
        do { secret = try keys.require(PublishKeys.metaAppSecret) } catch { throw SocialSupport.map(error, service: Self.service) }
        let client = InstagramClient(transport: transport, appSecret: secret, session: token, account: account)

        let handle = try RenderSource.open(source.file)
        defer { try? handle.close() }
        let stamp = try SocialSupport.stamp(handle)
        let fingerprint = try await SocialSupport.fingerprint(handle, path: source.file.path)
        let job = Job(client: client, account: account, projectDir: projectDir, projectId: source.projectId,
                      file: source.file, handle: handle, stamp: stamp, fingerprint: fingerprint,
                      caption: caption, shareToFeed: shareToFeed, progress: progress)
        sidecar.caption = caption
        sidecar.shareToFeed = shareToFeed

        if let prior {
            let same = prior.render == fingerprint && prior.caption == caption && prior.shareToFeed == shareToFeed
                && prior.igUserId == account.igUserId
            if prior.mayHavePosted {
                return try await settle(prior, job, same: same, retryPublish: retryPublish)
            }
            if prior.state != .done, same, let session = sessions(source.projectId).load(), session.containerId == prior.containerId {
                if let result = try await resume(prior, session, job) { return result }
            }
            // Nothing was ever sent to `media_publish` for this attempt, so it is safe to start over.
        }
        return try await fresh(job)
    }

    /// An earlier run may have posted. Only a `PUBLISHED` container or the explicit flag moves past this.
    private func settle(_ prior: InstagramAttempt, _ job: Job, same: Bool, retryPublish: Bool) async throws(PublishError) -> InstagramUploadResult {
        guard prior.igUserId == job.account.igUserId else {
            throw .socialUnknownOutcome("an earlier run may already have posted this to @\(prior.account). Select that account and rerun to check.")
        }
        let status: InstagramContainerStatus?
        do throws(SocialError) {
            status = try await job.client.containerStatus(prior.containerId)
        } catch {
            switch error {
            // Only "object does not exist" means the container is gone (which still proves nothing about the post).
            case .remote(code: "HTTP 400, code 100, subcode 33"): status = nil
            default: throw SocialSupport.map(error, service: Self.service)
            }
        }
        if status?.code == .published { return try await finish(prior, job) }
        guard retryPublish else {
            var attempt = prior
            attempt.state = .unknownOutcome
            try record(attempt, job)
            throw .socialUnknownOutcome(Self.unknownMessage(prior.account))
        }
        if status?.code == .unknown {
            throw .socialUnknownOutcome("Instagram did not report the state of the earlier upload, so it may already have posted this. Check @\(prior.account) and try again later.")
        }
        if same {
            switch status?.code {
            case .finished: return try await publish(prior, job)
            case .inProgress: return try await pollAndPublish(prior, job)
            default: break
            }
        }
        return try await fresh(job)
    }

    /// Continues an unfinished attempt. Nil means the container is dead and a new one is needed.
    private func resume(_ prior: InstagramAttempt, _ session: InstagramSession, _ job: Job) async throws(PublishError) -> InstagramUploadResult? {
        let status = try await remote { () async throws(SocialError) in try await job.client.containerStatus(prior.containerId) }
        switch status.code {
        case .published: return try await finish(prior, job)
        case .finished: return try await publish(prior, job)
        case .error, .expired:
            try? sessions(job.projectId).delete()
            return nil
        case .inProgress, .unknown:
            if prior.state == .processing { return try await pollAndPublish(prior, job) }
            let reported = status.bytesTransferred ?? 0
            let offset = reported >= 0 && reported <= job.fingerprint.size ? reported : 0
            return try await send(prior, session.uri, from: offset, job)
        }
    }

    private func fresh(_ job: Job) async throws(PublishError) -> InstagramUploadResult {
        try await remote { () async throws(SocialError) in try await job.client.checkPublishingLimit() }
        let container = try await remote { () async throws(SocialError) in
            try await job.client.createContainer(caption: job.caption, shareToFeed: job.shareToFeed)
        }
        let session = InstagramSession(containerId: container.id, uri: container.uri)
        do { try sessions(job.projectId).save(session) } catch { throw SocialSupport.map(error, service: Self.service) }
        let attempt = InstagramAttempt(state: .uploading, render: job.fingerprint, started: Date(), containerId: container.id,
                                       account: job.account.username, igUserId: job.account.igUserId,
                                       caption: job.caption, shareToFeed: job.shareToFeed)
        // Session and sidecar are durable before the first byte leaves.
        try record(attempt, job)
        return try await send(attempt, container.uri, from: 0, job)
    }

    private func send(_ prior: InstagramAttempt, _ uri: InstagramUploadURI, from offset: Int64, _ job: Job) async throws(PublishError) -> InstagramUploadResult {
        let size = job.stamp.size
        try SocialSupport.verify(job.stamp, handle: job.handle, path: job.file.path)
        if offset < size {
            let report = job.progress
            report(.uploading(Double(offset) / Double(size)))
            try await remote { () async throws(SocialError) in
                try await job.client.uploadBytes(uri, file: job.handle, offset: offset, size: size) { sent in
                    report(.uploading(Double(offset + sent) / Double(size)))
                }
            }
        }
        try SocialSupport.verify(job.stamp, handle: job.handle, path: job.file.path)
        var attempt = prior
        attempt.state = .processing
        try record(attempt, job)
        return try await pollAndPublish(attempt, job)
    }

    private func pollAndPublish(_ attempt: InstagramAttempt, _ job: Job) async throws(PublishError) -> InstagramUploadResult {
        job.progress(.processing)
        for index in 0..<Self.pollAttempts {
            if index > 0 {
                do { try await sleep(.seconds(15)) } catch { throw .cancelled }
            }
            let status = try await remote { () async throws(SocialError) in try await job.client.containerStatus(attempt.containerId) }
            switch status.code {
            case .finished: return try await publish(attempt, job)
            case .published: return try await finish(attempt, job)
            case .error, .expired:
                try? sessions(job.projectId).delete()
                let detail = status.detail.isEmpty ? "" : " (\(status.detail))"
                throw .remote("Instagram could not process the video: \(status.code.rawValue)\(detail). Nothing was posted.")
            case .inProgress, .unknown: continue
            }
        }
        throw .remote("Instagram is still processing the video. Nothing is posted yet; run the upload again to continue.")
    }

    /// `publishAttempted` is durable before the request leaves; only a definite rejection takes it back.
    private func publish(_ prior: InstagramAttempt, _ job: Job) async throws(PublishError) -> InstagramUploadResult {
        if Task.isCancelled { throw .cancelled }
        var attempt = prior
        attempt.state = .publishAttempted
        try record(attempt, job)
        do throws(SocialError) {
            attempt.mediaId = try await job.client.publish(containerId: attempt.containerId)
        } catch {
            guard error == .unknownOutcome else {
                // Meta rejected the request, so nothing was posted. A retry of an unknown outcome stays unknown.
                if !prior.mayHavePosted {
                    attempt.state = .processing
                    try record(attempt, job)
                }
                throw SocialSupport.map(error, service: Self.service)
            }
            attempt.state = .unknownOutcome
            try? record(attempt, job)
            throw .socialUnknownOutcome(Self.unknownMessage(attempt.account))
        }
        return try await finish(attempt, job)
    }

    /// Records the post at once, then drops the session, logs a $0 ledger line and fetches the permalink.
    private func finish(_ prior: InstagramAttempt, _ job: Job) async throws(PublishError) -> InstagramUploadResult {
        var attempt = prior
        attempt.state = .done
        attempt.finished = Date()
        var sidecar = try InstagramSidecar.load(projectDir: job.projectDir)
        sidecar.caption = job.caption
        sidecar.shareToFeed = job.shareToFeed
        sidecar.attempt = attempt
        sidecar.published = attempt
        try sidecar.save(projectDir: job.projectDir)
        try? sessions(job.projectId).delete()
        SocialSupport.ledger(paths: paths, projectId: job.projectId, service: "instagram", operation: "reel")
        if let mediaId = attempt.mediaId, let link = try? await job.client.permalink(mediaId: mediaId) {
            attempt.permalink = link
            sidecar.attempt = attempt
            sidecar.published = attempt
            try? sidecar.save(projectDir: job.projectDir)
        }
        return InstagramUploadResult(mediaId: attempt.mediaId, permalink: attempt.permalink, account: attempt.account)
    }

    private func record(_ attempt: InstagramAttempt, _ job: Job) throws(PublishError) {
        var sidecar = try InstagramSidecar.load(projectDir: job.projectDir)
        sidecar.caption = job.caption
        sidecar.shareToFeed = job.shareToFeed
        sidecar.attempt = attempt
        try sidecar.save(projectDir: job.projectDir)
    }

    static func postedMessage(_ posted: InstagramAttempt) -> String {
        let link = posted.permalink.map { ": \($0)" } ?? ""
        return "already posted to @\(posted.account)\(link) (use --again to post another copy)"
    }
}
