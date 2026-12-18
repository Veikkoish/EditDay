import EditDayCore
@testable import EditDayMedia
import EditDayServices
import Foundation
import Synchronization
@testable import EditDayPipeline

/// Answers requests in order and records them. Never touches the network.
final class ScriptedSocialTransport: SocialTransport {
    struct Recorded: Sendable {
        var request: URLRequest
        var body: Data
        var path: String { request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.path } ?? "" }
        var query: String { request.url?.query ?? "" }
        var form: String { String(decoding: request.httpBody ?? Data(), as: UTF8.self) }
    }
    private struct State {
        var queue: [Result<SocialResponse, SocialError>]
        var requests: [Recorded] = []
    }
    private let state: Mutex<State>
    let onBytes: @Sendable () -> Void

    init(_ replies: [Result<SocialResponse, SocialError>] = [], onBytes: @escaping @Sendable () -> Void = {}) {
        state = Mutex(State(queue: replies))
        self.onBytes = onBytes
    }

    var requests: [Recorded] { state.withLock { $0.requests } }
    var remaining: Int { state.withLock { $0.queue.count } }
    func count(path suffix: String) -> Int { requests.filter { $0.path.hasSuffix(suffix) }.count }

    private func next(_ recorded: Recorded) throws(SocialError) -> SocialResponse {
        let next = state.withLock { s -> Result<SocialResponse, SocialError>? in
            s.requests.append(recorded)
            return s.queue.isEmpty ? nil : s.queue.removeFirst()
        }
        guard let next else { throw .setup("unscripted request") }
        return try next.get()
    }

    func send(_ request: URLRequest, maxBytes: Int) async throws(SocialError) -> SocialResponse {
        try next(Recorded(request: request, body: request.httpBody ?? Data()))
    }

    func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(SocialError) -> SocialResponse {
        onBytes()
        var data = Data()
        do {
            try file.seek(toOffset: UInt64(offset))
            data = try file.read(upToCount: length) ?? Data()
        } catch { throw .io("read") }
        return try next(Recorded(request: request, body: data))
    }

    func uploadStream(_ request: URLRequest, file: FileHandle, offset: Int64, length: Int64,
                      progress: @escaping @Sendable (Int64) -> Void) async throws(SocialError) -> SocialResponse {
        let response = try await upload(request, from: file, offset: offset, length: Int(length))
        progress(length)
        return response
    }
}

func socialReply(_ status: Int = 200, _ body: String = "{}") -> Result<SocialResponse, SocialError> {
    .success(SocialResponse(status: status, body: Data(body.utf8)))
}

/// A project with a current final render and a temp EDITDAY_HOME that has app keys.
final class SocialSandbox {
    let root: URL
    let paths: EditDayPaths
    let dir: URL
    let store: ProjectStore
    let render: URL

    static let appSecret = "SENTINEL-APP-SECRET"
    static let clientSecret = "SENTINEL-CLIENT-SECRET"

    init(bytes: Int64? = nil, duration: Double = 10) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("editday-social-\(UUID().uuidString)", isDirectory: true)
        paths = EditDayPaths(environment: ["HOME": root.path, "EDITDAY_HOME": root.appendingPathComponent(".editday").path])
        dir = root.appendingPathComponent("project", isDirectory: true)
        store = try ProjectStore.create(at: dir, project: Project(id: "p1", title: "Test"))
        render = dir.appendingPathComponent("renders/p1-v0.mp4")
        try Data("tiny render".utf8).write(to: render)
        if let bytes, truncate(render.path, off_t(bytes)) != 0 { throw CocoaError(.fileWriteUnknown) }
        try record(duration: duration)
        try FileManager.default.createDirectory(at: paths.secretsDir, withIntermediateDirectories: true)
        try Data("""
        META_APP_ID=app1
        META_APP_SECRET=\(Self.appSecret)
        TIKTOK_CLIENT_KEY=key1
        TIKTOK_CLIENT_SECRET=\(Self.clientSecret)
        """.utf8).write(to: paths.secretsDir.appendingPathComponent("publish.env"))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var secrets: Secrets { Secrets(environment: [:], paths: paths) }

    func record(duration: Double, version: Int = 0) throws {
        let record = RenderRecord(
            report: ExportReport(file: render, duration: duration, loudnessIn: nil, loudnessOut: nil, gainDB: 0, elapsed: 0),
            preset: "final", preview: false, timelineDuration: duration, captionCount: 0, projectVersion: version)
        try TranscriptFiles.write(record, to: dir.appendingPathComponent(RenderProject.recordFile))
    }
}

func publishFailure<T>(_ body: () async throws(PipelineError) -> T) async -> PublishError? {
    do throws(PipelineError) {
        _ = try await body()
        return nil
    } catch {
        if case .publish(let failure) = error { return failure }
        return nil
    }
}
