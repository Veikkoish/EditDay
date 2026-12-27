import EditDayCore
import EditDayMedia
import EditDayPipeline
import Foundation
import Observation

/// Keeping the face in the frame, and punch-ins, from the inspector: looks for faces in the background and says what came of it.
@MainActor @Observable
final class FramingModel {
    /// How the clip the inspector shows is framed; nil until known.
    private(set) var info: FaceFraming?
    /// The work under way, as in the top bar.
    private(set) var job: String?
    /// Why clips that should follow a face do not.
    private(set) var problem: String?
    /// What the last action left as it was, in words.
    private(set) var remarks: [String] = []

    @ObservationIgnored weak var project: ProjectModel?
    @ObservationIgnored private var problemFiles: [URL] = []
    @ObservationIgnored private var shown: String?
    @ObservationIgnored private var work: Task<Void, Never>?

    var busy: Bool { job != nil }
    var progress: WorkItem? { project?.work.items.first { $0.id == job } }

    func close() {
        work?.cancel()
        project = nil
    }

    func cancel() { if let job { _ = project?.work.cancel(job) } }

    // MARK: - Changing it

    /// Nil = all clips.
    func follow(_ on: Bool, _ ids: [String]?) {
        change { session, report throws(PipelineError) in
            let made = try await session.followFace(ids, on, progress: report)
            var remarks: [String] = []
            if !made.nobody.isEmpty { remarks.append("\(counted(made.nobody.count, "clip")): no face found, so the middle stays") }
            if !made.fills.isEmpty { remarks.append("\(counted(made.fills.count, "clip")): the shape of the video already") }
            return remarks
        }
    }

    /// Nil = all clips.
    func punch(_ what: PunchInChange, _ ids: [String]?) {
        change { session, report throws(PipelineError) in
            try await session.punchIn(ids, what, progress: report).remarks { counted($0.count, "clip") }
        }
    }

    private func change(_ operation: @escaping @Sendable (ProjectSession, @escaping @Sendable (Double) -> Void) async throws(PipelineError) -> [String]) {
        guard let project, !busy else { return }
        run { [weak self] report in
            var failure: PipelineError?, remarks: [String] = []
            do throws(PipelineError) { remarks = try await operation(project.session, report) } catch { failure = error }
            await project.sync()
            guard let self else { return }
            self.remarks = remarks
            if let failure {
                if !Self.isCancelled(failure) { project.errorMessage = failure.message }
            } else { self.problem = nil }
        }
    }

    /// Measurements can be thrown away, and a project can come from another Mac: makes what is missing.
    func measureMissing() {
        guard let project, project.sectionPreparationEnabled, !busy else { return }
        let inputs = project.content.inputs, files = FaceCache.files(inputs)
        guard !files.isEmpty else { return problem = nil }
        // Not the same failure over and over, but other files are worth a try.
        if problem != nil {
            guard files != problemFiles else { return }
            problem = nil
        }
        work = Task { [weak self] in
            guard await Task.detached(operation: { FaceCache.isMissing(inputs) }).value, let self, !self.busy else { return }
            self.measure()
        }
    }

    func measure() {
        guard let project, !busy else { return }
        problem = nil
        let inputs = project.content.inputs
        run { [weak self] report in
            do throws(PipelineError) {
                try await FaceCache.ensure(inputs, pastFailures: true, progress: report)
            } catch {
                self?.problemFiles = FaceCache.files(inputs)
                self?.problem = Self.isCancelled(error) ? "Not looked for the face yet, so the middle shows." : error.message
            }
            // Also after a failure: other files may be done.
            project.playback.rebuild(session: project.session, debounce: false)
        }
    }

    private func run(_ operation: @escaping @MainActor (@escaping @Sendable (Double) -> Void) async -> Void) {
        guard let tracker = project?.work else { return }
        let id = tracker.begin("Finding faces", fraction: 0) { [weak self] in self?.work?.cancel() }
        job = id
        work = Task { [weak self] in
            await operation(tracker.reporter(id))
            tracker.end(id)
            self?.job = nil
            self?.refresh()
            self?.measureMissing()
        }
    }

    private static func isCancelled(_ error: PipelineError) -> Bool {
        if case .render(.cancelled) = error { true } else { false }
    }

    // MARK: - Showing it

    /// The inspector shows this clip (nil: no such section any more).
    func inspect(_ id: String?) {
        if id != shown { info = nil; remarks = [] }
        shown = id
        refresh()
    }

    func inspecting(_ id: String) -> Bool { shown == id }

    func refresh() {
        guard let id = shown, let content = project?.content else { return }
        Task { [weak self] in
            let info = await Task.detached { FaceFraming.of(id, in: content) }.value
            guard let self, self.shown == id else { return }
            self.info = info
        }
    }

    /// For snapshots, which do not wait.
    func showStill(_ info: FaceFraming?, for id: String) { shown = id; self.info = info }
}
