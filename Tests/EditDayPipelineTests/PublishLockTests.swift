import EditDayCore
@testable import EditDayServices
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

private let initOK = socialReply(200, #"{"data":{"publish_id":"pub1","upload_url":"https://open-upload.example.test/v/?t=1"},"error":{"code":"ok"}}"#)
private let inbox = socialReply(200, #"{"data":{"status":"SEND_TO_USER_INBOX","uploaded_bytes":0},"error":{"code":"ok"}}"#)

private func connect(_ sb: SocialSandbox) throws {
    try TikTokToken.store(paths: sb.paths).save(TikTokToken(
        access: "SENTINEL-TT-ACCESS", expiry: Date().addingTimeInterval(7200), refresh: "SENTINEL-TT-REFRESH",
        refreshExpiry: Date().addingTimeInterval(100 * 86_400), openId: "o1", displayName: "Friday",
        scopes: TikTokOAuth.scopes))
}

private func upload(_ sb: SocialSandbox, _ t: any SocialTransport, wait: Duration = .seconds(40)) async -> PublishError? {
    await upload(paths: sb.paths, secrets: sb.secrets, dir: sb.dir, t, wait: wait)
}

private func upload(paths: EditDayPaths, secrets: Secrets, dir: URL, _ t: any SocialTransport,
                    wait: Duration = .seconds(40)) async -> PublishError? {
    await publishFailure { () async throws(PipelineError) in
        try await TikTokPublisher(paths: paths, secrets: secrets, transport: t, sleep: { _ in },
                                  loopbackTimeout: .milliseconds(300), lockWait: wait)
            .upload(projectDir: dir, caption: "my caption")
    }
}

/// Holds every request until `open` is set, so an upload keeps the publish lock as long as the test wants.
private final class GatedTransport: SocialTransport {
    let inner: ScriptedSocialTransport
    let entered = Mutex(false)
    let open = Mutex(false)
    init(_ inner: ScriptedSocialTransport) { self.inner = inner }

    private func gate() async {
        entered.withLock { $0 = true }
        while !open.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func send(_ request: URLRequest, maxBytes: Int) async throws(SocialError) -> SocialResponse {
        await gate()
        return try await inner.send(request, maxBytes: maxBytes)
    }

    func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(SocialError) -> SocialResponse {
        try await inner.upload(request, from: file, offset: offset, length: length)
    }

    func uploadStream(_ request: URLRequest, file: FileHandle, offset: Int64, length: Int64,
                      progress: @escaping @Sendable (Int64) -> Void) async throws(SocialError) -> SocialResponse {
        try await inner.uploadStream(request, file: file, offset: offset, length: length, progress: progress)
    }
}

private final class Held: Sendable {
    private let lock: Mutex<PublishLock?>
    init(_ lock: PublishLock) { self.lock = Mutex(lock) }
    func release() { lock.withLock { $0 = nil } }
}

/// S4 (c): the publish lock between a draft save and an upload, and between two publishers. No network.
@Suite struct PublishLockTests {
    @Test(.timeLimit(.minutes(1))) func anUploadWaitsOutADraftSave() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        // A caption draft save (any platform's) holds the lock for a moment as the upload starts.
        let draft = Held(try PublishLock.acquire(projectDir: sb.dir, kind: .brief))
        // Off the cooperative pool: under a full test run a task could be scheduled after the upload gave up.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { draft.release() }
        let t = ScriptedSocialTransport([initOK, socialReply(201), inbox])
        #expect(await upload(sb, t) == nil)
        #expect(try TikTokSidecar.load(projectDir: sb.dir).sent?.publishId == "pub1")
    }

    @Test(.timeLimit(.minutes(1))) func twoConcurrentPublishersOneProceedsOneIsRefused() async throws {
        let sb = try SocialSandbox()
        try connect(sb)
        let gated = GatedTransport(ScriptedSocialTransport([initOK, socialReply(201), inbox]))
        let paths = sb.paths, secrets = sb.secrets, dir = sb.dir
        let first = Task { await upload(paths: paths, secrets: secrets, dir: dir, gated) }
        while !gated.entered.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        // The first upload holds the lock mid-request: the second is refused at once, not after the wait.
        let started = ContinuousClock.now
        let second = ScriptedSocialTransport([initOK, socialReply(201), inbox])
        #expect(await upload(sb, second, wait: .seconds(40)) == .inProgress)
        #expect(ContinuousClock.now - started < .seconds(15))
        #expect(second.requests.isEmpty)
        gated.open.withLock { $0 = true }
        #expect(await first.value == nil)
        #expect(try TikTokSidecar.load(projectDir: sb.dir).sent?.publishId == "pub1")
    }

    @Test(.timeLimit(.minutes(1))) func racingAcquirersGetExactlyOneLock() async throws {
        let sb = try SocialSandbox()
        let dir = sb.dir
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    do throws(PublishError) {
                        let lock = try await PublishLock.acquireWaiting(projectDir: dir, timeout: .milliseconds(150))
                        try? await Task.sleep(for: .milliseconds(400))
                        withExtendedLifetime(lock) {}
                        return true
                    } catch {
                        #expect(error == .inProgress)
                        return false
                    }
                }
            }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
        #expect(results.filter { $0 }.count == 1)
    }

    @Test func aDeadOwnersLineIsNotALiveUpload() throws {
        let sb = try SocialSandbox()
        try Data("long 999999\n".utf8).write(to: sb.dir.appendingPathComponent(PublishLock.fileName))
        #expect(!PublishLock.holderIsLiveLong(projectDir: sb.dir))
        let lock = try PublishLock.acquire(projectDir: sb.dir)
        #expect(PublishLock.holderIsLiveLong(projectDir: sb.dir))
        withExtendedLifetime(lock) {}
    }
}
