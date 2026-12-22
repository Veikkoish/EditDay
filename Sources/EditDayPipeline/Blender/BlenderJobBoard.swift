import EditDayCore
import Foundation
import Synchronization

/// A Blender render in progress, wherever it was started: in the app, or by an agent in a terminal.
public struct BlenderJob: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var pid: Int32
    /// Folder of the project it renders for.
    public var project: String
    public var title: String
    public var step: String
    public var fraction: Double
    public var secondsLeft: Double?
    public var started: Date
    /// Queued behind another render.
    public var isWaiting: Bool { step == BlenderStep.waiting.title }

    public init(id: String, pid: Int32, project: String, title: String, step: String, fraction: Double, secondsLeft: Double? = nil, started: Date) {
        self.id = id; self.pid = pid; self.project = project; self.title = title
        self.step = step; self.fraction = fraction; self.secondsLeft = secondsLeft; self.started = started
    }
}

/// One small file per running render, so the app can show and cancel a render that another process is doing.
public struct BlenderJobBoard: Sendable {
    let folder: URL
    /// A job writes at least this often while its process lives; one silent for longer has crashed.
    static let heartbeat: TimeInterval = 5, silence: TimeInterval = 60

    public init(paths: EditDayPaths) { folder = paths.cacheDir.appendingPathComponent("blender/jobs", isDirectory: true) }

    /// Renders going on now, oldest first, then the ones waiting for them.
    public func running(now: Date = Date()) -> [BlenderJob] {
        let fm = FileManager.default
        let jobs = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.compactMap { name -> BlenderJob? in
            let file = folder.appendingPathComponent(name)
            guard let written = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
                  let data = try? Data(contentsOf: file), let job = try? JSONDecoder().decode(BlenderJob.self, from: data) else { return nil }
            let alive = kill(job.pid, 0) == 0 || errno == EPERM
            guard alive, now.timeIntervalSince(written) < Self.silence else {
                remove(job.id)
                return nil
            }
            return job
        }
        return jobs.sorted { $0.isWaiting != $1.isWaiting ? $1.isWaiting : $0.started < $1.started }
    }

    /// Asks the process doing `id` to stop. It notices within a second and keeps its finished frames.
    public func cancel(_ id: String) {
        guard FileManager.default.fileExists(atPath: file(id).path) else { return }
        try? Data().write(to: request(id))
    }

    func isCancelled(_ id: String) -> Bool { FileManager.default.fileExists(atPath: request(id).path) }

    func write(_ job: BlenderJob) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(job) { try? data.write(to: file(job.id), options: .atomic) }
    }

    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: request(id))
    }

    private func file(_ id: String) -> URL { folder.appendingPathComponent("\(id).json") }
    private func request(_ id: String) -> URL { folder.appendingPathComponent("\(id).cancel") }

    typealias Report = @Sendable (_ step: String, _ fraction: Double, _ secondsLeft: Double?) -> Void

    /// Runs `body` as a job on the board. A cancel request from elsewhere cancels it like its own task.
    func track<T: Sendable>(_ title: String, project: URL, _ body: @escaping @Sendable (@escaping Report) async throws(PipelineError) -> T)
        async throws(PipelineError) -> T {
        let state = JobState(BlenderJob(id: UUID().uuidString, pid: getpid(), project: project.path, title: title,
                                        step: BlenderStep.reading.title, fraction: 0, started: Date()), board: self)
        state.write()
        let work = Task { () async -> Result<T, PipelineError> in
            do throws(PipelineError) { return .success(try await body { state.report($0, $1, $2) }) } catch { return .failure(error) }
        }
        let watch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                if isCancelled(state.id) { work.cancel(); return }
                state.beat()
            }
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        watch.cancel()
        state.finish()
        return try result.get()
    }

    /// Writes at most twice a second, and never after the end.
    private final class JobState: Sendable {
        let id: String
        private let board: BlenderJobBoard
        private let state: Mutex<(job: BlenderJob, written: Date, over: Bool)>

        init(_ job: BlenderJob, board: BlenderJobBoard) {
            id = job.id
            self.board = board
            state = Mutex((job, .distantPast, false))
        }

        func report(_ step: String, _ fraction: Double, _ left: Double?) {
            state.withLock { s in
                let news = s.job.step != step
                s.job.step = step
                s.job.fraction = min(1, max(0, fraction.isFinite ? fraction : 0))
                s.job.secondsLeft = left
                if news || Date().timeIntervalSince(s.written) >= 0.5 { put(&s) }
            }
        }

        func write() { state.withLock { put(&$0) } }
        func beat() { state.withLock { if Date().timeIntervalSince($0.written) >= BlenderJobBoard.heartbeat { put(&$0) } } }
        func finish() { state.withLock { $0.over = true; board.remove(id) } }

        private func put(_ s: inout (job: BlenderJob, written: Date, over: Bool)) {
            guard !s.over else { return }
            s.written = Date()
            board.write(s.job)
        }
    }
}

extension BlenderShots {
    public var jobs: BlenderJobBoard { BlenderJobBoard(paths: paths) }

    /// Renders as one visible, cancellable job, one at a time with every other Blender render on this Mac. `body` also saves
    /// the result in the project, so that the next render in the queue starts from it.
    func tracked<T: Sendable>(_ title: String, progress: Progress?, _ body: @escaping @Sendable (@escaping Progress) async throws(PipelineError) -> T)
        async throws(PipelineError) -> T {
        try await jobs.track(title, project: projectDir) { (report) async throws(PipelineError) in
            let both: Progress = { step, fraction in
                progress?(step, fraction)
                report(step.title, step.overall(fraction), nil)
            }
            return try await workspace.alone(waiting: { both(.waiting, 0) }) { () async throws(PipelineError) in try await body(both) }
        }
    }
}
