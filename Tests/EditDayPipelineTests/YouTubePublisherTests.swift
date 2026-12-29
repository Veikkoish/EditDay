import EditDayCore
@testable import EditDayMedia
import EditDayServices
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

private final class ScriptTransport: GoogleTransport {
    private struct State {
        var queue: [Result<GoogleResponse, YouTubeError>]
        var requests: [URLRequest] = []
    }
    private let state: Mutex<State>
    let onUpload: @Sendable () -> Void

    init(_ replies: [Result<GoogleResponse, YouTubeError>], onUpload: @escaping @Sendable () -> Void = {}) {
        state = Mutex(State(queue: replies))
        self.onUpload = onUpload
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var posts: Int { requests.filter { $0.httpMethod == "POST" }.count }

    func send(_ request: URLRequest, maxBytes: Int) async throws(YouTubeError) -> GoogleResponse {
        let next = state.withLock { s -> Result<GoogleResponse, YouTubeError>? in
            s.requests.append(request)
            return s.queue.isEmpty ? nil : s.queue.removeFirst()
        }
        guard let next else { throw .setup("unscripted request") }
        return try next.get()
    }

    func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(YouTubeError) -> GoogleResponse {
        onUpload()
        return try await send(request, maxBytes: .max)
    }
}

private func reply(_ status: Int, _ headers: [String: String] = [:], _ body: String = "") -> Result<GoogleResponse, YouTubeError> {
    .success(GoogleResponse(status: status, headers: headers, body: Data(body.utf8)))
}

private let session = reply(200, ["location": "https://www.googleapis.com/upload?upload_id=SENTINEL-SESSION"])
private func created(_ id: String = "vid1") -> Result<GoogleResponse, YouTubeError> {
    reply(201, [:], #"{"id":"\#(id)","status":{"privacyStatus":"private"}}"#)
}

private final class PublishSandbox {
    let root: URL
    let paths: EditDayPaths
    let dir: URL
    let store: ProjectStore
    let render: URL
    let drafts = PublishDrafts(title: "My video", description: "About it")

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("editday-publish-\(UUID().uuidString)", isDirectory: true)
        paths = EditDayPaths(environment: ["HOME": root.path, "EDITDAY_HOME": root.appendingPathComponent(".editday").path])
        dir = root.appendingPathComponent("project", isDirectory: true)
        store = try ProjectStore.create(at: dir, project: Project(id: "p1", title: "Test"))
        render = dir.appendingPathComponent("renders/p1-v0.mp4")
        try Data("tiny render".utf8).write(to: render)
        try record(file: render)
        try FileManager.default.createDirectory(at: paths.secretsDir, withIntermediateDirectories: true)
        try Data(#"{"installed":{"client_id":"id","client_secret":"SENTINEL-CLIENT"}}"#.utf8)
            .write(to: paths.secretsDir.appendingPathComponent("client_secret_test.json"))
        try TokenStore(paths: paths).save(YouTubeToken(
            refreshToken: "SENTINEL-REFRESH", accessToken: "SENTINEL-ACCESS", expiresAt: Date().addingTimeInterval(3600),
            scopes: GoogleOAuth.scopes, channelId: "UC1", channelTitle: "Friday"))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func record(file: URL, preset: String = "final", version: Int = 0) throws {
        let record = RenderRecord(
            report: ExportReport(file: file, duration: 1, loudnessIn: nil, loudnessOut: nil, gainDB: 0, elapsed: 0),
            preset: preset, preview: preset == "preview", timelineDuration: 1, captionCount: 0, projectVersion: version)
        try TranscriptFiles.write(record, to: dir.appendingPathComponent(RenderProject.recordFile))
    }

    func publisher(_ transport: ScriptTransport) -> YouTubePublisher {
        YouTubePublisher(paths: paths, secrets: Secrets(environment: [:], paths: paths), transport: transport,
                         sleep: { _ in }, loopbackTimeout: .milliseconds(200))
    }

    var sessions: SessionStore { SessionStore(paths: paths) }

    func upload(_ transport: ScriptTransport, again: Bool = false) async throws(PipelineError) -> YouTubeUploadResult {
        try await publisher(transport).upload(projectDir: dir, drafts: drafts, again: again)
    }

    func seedSession() throws {
        try sessions.save(.init(
            uri: try #require(YouTubeSessionURI("https://www.googleapis.com/upload?upload_id=SENTINEL-SESSION")),
            render: try RenderSource.fingerprint(render.standardizedFileURL), title: drafts.title,
            description: drafts.description, privacy: drafts.privacy, started: Date()), projectId: "p1")
    }
}

@Suite(.heavyMedia) struct YouTubePublisherTests {
    @Test func uploadRecordsSidecarAndLedger() async throws {
        let sb = try PublishSandbox()
        let dir = sb.dir, paths = sb.paths
        let durable = Mutex(false)
        let t = ScriptTransport([session, created()], onUpload: {
            let record = try? PublishRecord.load(projectDir: dir)
            let saved = SessionStore(paths: paths).load(projectId: "p1") != nil
            durable.withLock { $0 = saved && record?.youtube.upload?.state == .uploading }
        })
        let result = try await sb.upload(t)
        #expect(durable.withLock { $0 }, "session and sidecar are written before the first byte")
        #expect(result.url == "https://youtu.be/vid1" && result.studioURL == "https://studio.youtube.com/video/vid1/edit")
        #expect(result.channel == "Friday")
        let record = try PublishRecord.load(projectDir: dir)
        #expect(record.youtube.published?.state == .done && record.youtube.published?.videoId == "vid1")
        #expect(sb.sessions.load(projectId: "p1") == nil)
        let ledger = try String(contentsOf: paths.usageFile, encoding: .utf8)
        #expect(ledger.contains("\"service\":\"youtube\""))
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("publish.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func staleRenderIsRefused() async throws {
        let sb = try PublishSandbox()
        try sb.store.mutate(command: "edit") { $0.title = "Changed"; return "edited" }
        let t = ScriptTransport([])
        await #expect(throws: PipelineError.publish(.invalid("No final render of v1. Render first."))) { try await sb.upload(t) }
        #expect(t.requests.isEmpty)
    }

    @Test func previewRenderIsRefused() async throws {
        let sb = try PublishSandbox()
        try sb.record(file: sb.render, preset: "preview")
        await #expect(throws: PipelineError.publish(.invalid("No final render of v0. Render first."))) {
            try await sb.upload(ScriptTransport([]))
        }
    }

    /// It used to say that there was no render, right after one.
    @Test func aLargerExportAloneSaysWhatIsMissing() async throws {
        let sb = try PublishSandbox(), project = try sb.store.load()
        try FileManager.default.removeItem(at: sb.dir.appendingPathComponent(RenderProject.recordFile))
        try Data().write(to: sb.dir.appendingPathComponent("renders/\(project.id)-v0-4k-youtube.mp4"))
        await #expect(throws: PipelineError.publish(.invalid("Only a 4K file of v0 is exported. Publishing uploads the usual size: export that too."))) {
            try await sb.upload(ScriptTransport([]))
        }
    }

    @Test func missingRecordOrFileIsRefused() async throws {
        let sb = try PublishSandbox()
        // The file exists under the default name, but there is no fallback once it is not the recorded one.
        try sb.record(file: sb.dir.appendingPathComponent("renders/gone.mp4"))
        await #expect(throws: PipelineError.publish(.invalid("No final render of v0. Render first."))) {
            try await sb.upload(ScriptTransport([]))
        }
        try FileManager.default.removeItem(at: sb.dir.appendingPathComponent(RenderProject.recordFile))
        await #expect(throws: PipelineError.publish(.invalid("No final render of v0. Render first."))) {
            try await sb.upload(ScriptTransport([]))
        }
    }

    @Test func recordedOutOfTreeRenderIsAccepted() throws {
        let sb = try PublishSandbox()
        let out = sb.root.appendingPathComponent("elsewhere.mp4")
        try Data("other".utf8).write(to: out)
        try sb.record(file: out)
        let plan = try sb.publisher(ScriptTransport([])).plan(projectDir: sb.dir, drafts: sb.drafts)
        #expect(plan.file == out.standardizedFileURL.path && plan.bytes == 5)
    }

    @Test(arguments: [("", ""), (String(repeating: "a", count: 101), ""), ("a<b", ""), ("ok", "x > y"),
                      ("ok", String(repeating: "ä", count: 2501))])
    func invalidMetadata(title: String, description: String) {
        #expect(throws: PublishError.self) { try YouTubePublisher.validate(title: title, description: description) }
    }

    @Test func titleFallsBackToDraftAndPrivacyToPrivate() throws {
        let sb = try PublishSandbox()
        let p = sb.publisher(ScriptTransport([]))
        #expect(throws: PipelineError.publish(.invalid("no title: pass --title"))) {
            try p.resolveDrafts(projectDir: sb.dir, title: nil, description: nil, privacy: nil)
        }
        try p.saveDrafts(PublishDrafts(title: "Saved", description: "d", privacy: .public), projectDir: sb.dir)
        #expect(try p.resolveDrafts(projectDir: sb.dir, title: nil, description: nil, privacy: nil)
            == PublishDrafts(title: "Saved", description: "d", privacy: .private))
    }

    @Test func doneRefusesWithoutAgain() async throws {
        let sb = try PublishSandbox()
        _ = try await sb.upload(ScriptTransport([session, created()]))
        let t = ScriptTransport([])
        let expected = PipelineError.publish(.alreadyPublished(url: "https://youtu.be/vid1"))
        await #expect(throws: expected) { try await sb.upload(t) }
        #expect(expected.exitCode == 2 && t.requests.isEmpty)
        let again = try await sb.upload(ScriptTransport([session, created("vid2")]), again: true)
        #expect(again.videoId == "vid2")
    }

    @Test func failedAgainKeepsThePublishedRecord() async throws {
        let sb = try PublishSandbox()
        _ = try await sb.upload(ScriptTransport([session, created()]))
        await #expect(throws: PipelineError.self) {
            try await sb.upload(ScriptTransport([session, reply(400)]), again: true)
        }
        await #expect(throws: PipelineError.publish(.alreadyPublished(url: "https://youtu.be/vid1"))) {
            try await sb.upload(ScriptTransport([]))
        }
    }

    @Test func heldLockIsExit2() async throws {
        let sb = try PublishSandbox()
        let lock = try PublishLock.acquire(projectDir: sb.dir)
        await #expect(throws: PipelineError.publish(.inProgress)) { try await sb.upload(ScriptTransport([])) }
        #expect(PipelineError.publish(.inProgress).exitCode == 2)
        withExtendedLifetime(lock) {}
    }

    @Test func crashAfterCompletionDoesNotPostAgain() async throws {
        let sb = try PublishSandbox()
        try sb.seedSession()
        let t = ScriptTransport([created("finished")])
        let result = try await sb.upload(t)
        #expect(result.videoId == "finished" && t.posts == 0 && t.requests.count == 1)
    }

    @Test func incompleteSessionResumes() async throws {
        let sb = try PublishSandbox()
        try sb.seedSession()
        let t = ScriptTransport([reply(308, ["range": "bytes=0-3"]), created()])
        _ = try await sb.upload(t)
        #expect(t.posts == 0)
        #expect(t.requests.last?.value(forHTTPHeaderField: "Content-Range") == "bytes 4-10/11")
    }

    @Test func expiredSessionStartsFresh() async throws {
        let sb = try PublishSandbox()
        try sb.seedSession()
        let t = ScriptTransport([reply(404), session, created()])
        _ = try await sb.upload(t)
        #expect(t.posts == 1)
    }

    @Test func changedFingerprintDiscardsTheSession() async throws {
        let sb = try PublishSandbox()
        try sb.seedSession()
        try Data("a different render".utf8).write(to: sb.render)
        let t = ScriptTransport([reply(308), session, created()])
        _ = try await sb.upload(t)
        #expect(t.posts == 1)
        #expect(t.requests.last?.value(forHTTPHeaderField: "Content-Range") == "bytes 0-17/18")
    }

    @Test func changedFileWhoseOldSessionFinishedIsNotDuplicated() async throws {
        let sb = try PublishSandbox()
        try sb.seedSession()
        try Data("a different render".utf8).write(to: sb.render)
        let t = ScriptTransport([created("old")])
        await #expect(throws: PipelineError.publish(.alreadyPublished(url: "https://youtu.be/old"))) { try await sb.upload(t) }
        #expect(t.posts == 0)
    }

    @Test(arguments: [false, true])
    func finishedSessionWithOtherSettings(again: Bool) async throws {
        let sb = try PublishSandbox()
        try sb.seedSession()
        let t = ScriptTransport(again ? [created("old"), session, created("new")] : [created("old")])
        let drafts = PublishDrafts(title: "My video", description: "About it", privacy: .public)
        let publisher = sb.publisher(t)
        if again {
            let result = try await publisher.upload(projectDir: sb.dir, drafts: drafts, again: true)
            #expect(result.videoId == "new" && t.posts == 1)
        } else {
            let expected = PipelineError.publish(.publishedDifferently(
                privacy: "private", studioURL: "https://studio.youtube.com/video/old/edit"))
            await #expect(throws: expected) { try await publisher.upload(projectDir: sb.dir, drafts: drafts) }
            #expect(expected.message.contains("private") && expected.message.contains("/video/old/edit"))
            #expect(t.posts == 0)
            #expect(try PublishRecord.load(projectDir: sb.dir).youtube.published?.videoId == "old")
        }
    }

    @Test func uploadingWithoutASessionNeedsAgain() async throws {
        let sb = try PublishSandbox()
        var record = PublishRecord()
        record.youtube.upload = YouTubeUploadRecord(
            state: .uploading, render: try RenderSource.fingerprint(sb.render), started: Date())
        try record.save(projectDir: sb.dir)
        let t = ScriptTransport([])
        await #expect(throws: PipelineError.publish(.unknownOutcome)) { try await sb.upload(t) }
        #expect(t.requests.isEmpty)
        let result = try await sb.upload(ScriptTransport([session, created()]), again: true)
        #expect(result.videoId == "vid1")
    }

    @Test(arguments: ["overwrite", "replace"])
    func renderChangingMidUploadStopsBeforeTheNextChunk(how: String) async throws {
        let sb = try PublishSandbox()
        let render = sb.render
        let t = ScriptTransport([session, reply(308, ["range": "bytes=0-3"]), created()], onUpload: {
            if how == "replace" {
                try? Data("tiny render".utf8).write(to: render, options: .atomic)
            } else if let handle = try? FileHandle(forWritingTo: render) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data("more".utf8))
                try? handle.close()
            }
        })
        let publisher = YouTubePublisher(paths: sb.paths, secrets: Secrets(environment: [:], paths: sb.paths),
                                         transport: t, chunkSize: 4, sleep: { _ in })
        do {
            _ = try await publisher.upload(projectDir: sb.dir, drafts: sb.drafts)
            Issue.record("expected the upload to stop")
        } catch {
            #expect(error.message.contains("changed during the upload"))
        }
        #expect(t.requests.filter { $0.httpMethod == "PUT" }.count == 1)
    }

    @Test func finalRenderRefusesWhileUploading() async throws {
        let sb = try PublishSandbox()
        let lock = try PublishLock.acquire(projectDir: sb.dir)
        await #expect(throws: PipelineError.publish(.inProgress)) {
            try await RenderProject(paths: sb.paths).run(projectDir: sb.dir)
        }
        withExtendedLifetime(lock) {}
    }

    @Test func remoteFailureIsExit4AndKeepsTheSession() async throws {
        let sb = try PublishSandbox()
        let t = ScriptTransport([session] + Array(repeating: reply(503), count: 6))
        do {
            _ = try await sb.upload(t)
            Issue.record("expected a failure")
        } catch {
            #expect(error.exitCode == 4)
        }
        #expect(sb.sessions.load(projectId: "p1") != nil)
    }

    @Test func historyUntouchedAndUndoKeepsTheRecord() async throws {
        let sb = try PublishSandbox()
        try sb.store.mutate(command: "edit") { $0.title = "Changed"; return "edited" }
        try sb.record(file: sb.render, version: 1)
        let projectBytes = try Data(contentsOf: sb.store.projectFile)
        let history = try sb.store.historyFiles()
        _ = try await sb.upload(ScriptTransport([session, created()]))
        #expect(try Data(contentsOf: sb.store.projectFile) == projectBytes)
        #expect(try sb.store.historyFiles() == history)
        _ = try HistoryService(projectDir: sb.dir).undo()
        #expect(try PublishRecord.load(projectDir: sb.dir).youtube.published?.videoId == "vid1")
    }

    @Test func outputsAndDoctorHaveNoSecrets() async throws {
        let sb = try PublishSandbox()
        let failing = ScriptTransport([session, reply(400, [:], "SENTINEL-ACCESS")])
        var texts: [String] = []
        do { _ = try await sb.upload(failing) } catch {
            texts += [error.message, String(describing: error), String(reflecting: error)]
        }
        let status = sb.publisher(ScriptTransport([])).status(projectDir: sb.dir)
        texts += status.humanLines
        texts.append(String(decoding: try JSONEncoder().encode(status), as: UTF8.self))
        texts.append(try String(contentsOf: sb.dir.appendingPathComponent("publish.json"), encoding: .utf8))
        let result = try await sb.upload(ScriptTransport([reply(308), created()]))
        texts.append(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        texts += result.humanLines
        let doctor = Doctor(paths: sb.paths, secrets: Secrets(environment: [:], paths: sb.paths), searchDirs: [], environment: [:]).run()
        texts += doctor.humanLines
        #expect(doctor.humanLines.contains("[ok] YouTube client secret: found"))
        #expect(doctor.humanLines.contains("[ok] YouTube: connected as Friday"))
        for text in texts { #expect(!text.contains("SENTINEL")) }
    }

    @Test func offlineStatusWithoutSetup() throws {
        let sb = try PublishSandbox()
        try FileManager.default.removeItem(at: sb.paths.secretsDir)
        let t = ScriptTransport([])
        let status = sb.publisher(t).status(projectDir: nil)
        #expect(!status.clientConfigured && !status.connected)
        #expect(status.setupMessage?.contains(sb.paths.secretsDir.path) == true)
        #expect(t.requests.isEmpty)
    }

    @Test func disconnectKeepsSessions() async throws {
        let sb = try PublishSandbox()
        try sb.seedSession()
        let t = ScriptTransport([reply(200)])
        try await sb.publisher(t).disconnect()
        #expect(TokenStore(paths: sb.paths).load() == nil && sb.sessions.load(projectId: "p1") != nil)
        #expect(t.requests.first?.url?.absoluteString == "https://oauth2.googleapis.com/revoke")
    }
}
