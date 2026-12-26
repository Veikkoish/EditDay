import EditDayCore
import EditDayMedia
import EditDayPipeline
import Foundation
import Observation

/// Steadying clips from the inspector: measures in the background, shows a strength while its slider moves, and compares with
/// the picture as recorded.
@MainActor @Observable
final class StabilizeModel {
    /// A strength being tried out, not saved yet.
    struct Draft: Equatable {
        let ids: [String]
        var strength: Double
    }

    private(set) var draft: Draft?
    /// What it does to the clip the inspector shows.
    private(set) var info: StabilizationInfo?
    /// Shows the edit without any steadying. Never saved, never exported.
    var comparing = false { didSet { if comparing != oldValue { show() } } }
    /// The work under way, as in the top bar.
    private(set) var job: String?
    /// Why clips that should be steady are not.
    private(set) var problem: String?

    @ObservationIgnored weak var project: ProjectModel?
    @ObservationIgnored private var problemFiles: Set<URL> = []
    @ObservationIgnored private var shown: String?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var showing: Task<Void, Never>?
    @ObservationIgnored private var stale = false

    var busy: Bool { job != nil }
    var progress: WorkItem? { project?.work.items.first { $0.id == job } }

    func close() {
        work?.cancel()
        showing?.cancel()
        project = nil
    }

    func cancel() { if let job { _ = project?.work.cancel(job) } }

    // MARK: - Changing it

    /// The videos among the selected clips, `id` first.
    func targets(_ id: String) -> [String] {
        guard let project else { return [id] }
        let selected = project.timeline.selection.targets.compactMap { target -> String? in
            guard !project.timeline.isLocked(target) else { return nil }
            return switch target {
            case .picture(let cut): "V1:" + cut
            case .graphic(let overlay): overlay
            case .caption, .audio: nil
            }
        }
        guard selected.contains(id) else { return [id] }
        return [id] + selected.filter { $0 != id && StabilizationInfo.applies(to: $0, in: project.content) }.sorted()
    }

    func apply(_ changes: [StabilizationChange], to ids: [String]) {
        guard let project, !busy else { return }
        run("Measuring camera movement") { [weak self] report in
            var failure: PipelineError?
            do throws(PipelineError) { try await project.session.stabilize(ids, changes, progress: report) } catch { failure = error }
            await project.sync()
            guard let self else { return }
            self.draft = nil
            if failure == nil { self.problem = nil }
            // The preview is only built anew when something changed.
            if failure != nil { self.show() }
            if let failure, !Self.isCancelled(failure) { project.errorMessage = failure.message }
        }
    }

    /// While the slider moves.
    func drag(_ strength: Double, on ids: [String]) {
        guard !busy else { return }
        comparing = false
        draft = Draft(ids: ids, strength: min(1, max(0, strength)))
        show()
    }

    func drop() {
        guard let draft else { return }
        apply([.strength((draft.strength * 100).rounded() / 100)], to: draft.ids)
    }

    /// Measurements can be thrown away, and a project can come from another Mac: makes what is missing.
    func measureMissing() {
        guard let project, project.sectionPreparationEnabled, !busy else { return }
        let content = project.content
        // Not the same failure over and over, but other files are worth a try.
        if problem != nil {
            guard StabilizationCache.files(content.inputs) != problemFiles else { return }
            problem = nil
        }
        guard content.timeline.segments.contains(where: { $0.stabilize != nil }) || content.timeline.cutaways.contains(where: { $0.stabilize != nil })
        else { return }
        work = Task { [weak self] in
            guard await Task.detached(operation: { StabilizationCache.isMissing(content.inputs) }).value, let self, !self.busy else { return }
            self.measure()
        }
    }

    func measure() {
        guard let project, !busy else { return }
        problem = nil
        let inputs = project.content.inputs
        run("Measuring camera movement") { [weak self] report in
            do throws(PipelineError) {
                try await StabilizationCache.ensure(inputs, pastFailures: true, progress: report)
            } catch {
                self?.problemFiles = StabilizationCache.files(inputs)
                self?.problem = Self.isCancelled(error) ? "Not measured yet, so the clip shows as recorded." : error.message
            }
            // Also after a failure: other files may be done.
            project.playback.rebuild(session: project.session, debounce: false)
        }
    }

    private func run(_ title: String, _ operation: @escaping @MainActor (@escaping @Sendable (Double) -> Void) async -> Void) {
        guard let tracker = project?.work else { return }
        let id = tracker.begin(title, fraction: 0) { [weak self] in self?.work?.cancel() }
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

    /// The inspector shows `id` (nil: no such section any more).
    func inspect(_ id: String?) {
        if id != shown { info = nil; draft = nil; comparing = false }
        shown = id
        refresh()
    }

    func inspecting(_ id: String) -> Bool { shown == id }

    private func refresh() {
        guard let id = shown, let content = project?.content, draft == nil else { return }
        Task { [weak self] in
            let info = await Task.detached { StabilizationInfo.of(id, in: content) }.value
            guard let self, self.shown == id, self.draft == nil else { return }
            self.info = info
        }
    }

    func previewReplaced() {
        // It is built with the saved settings.
        if comparing || draft != nil { show() }
        refresh()
    }

    /// Shows the newest state; states that come while one is being worked out are skipped.
    private func show() {
        stale = true
        guard showing == nil else { return }
        showing = Task { [weak self] in
            while let self, self.stale, !Task.isCancelled, let project = self.project {
                self.stale = false
                if self.comparing {
                    project.playback.resteady(SteadySet())
                } else if let draft = self.draft {
                    let content = project.content
                    let tried = await Task.detached(priority: .userInitiated) {
                        StabilizationInfo.trying(strength: draft.strength, on: draft.ids, in: content)
                    }.value
                    guard !Task.isCancelled, !self.stale || self.draft != nil else { continue }
                    project.playback.resteady(tried.steady)
                    if draft.ids.first == self.shown { self.info = tried.info }
                } else {
                    project.playback.resteady(nil)
                }
                // Time for the frame to be drawn: a newer request would cancel it.
                try? await Task.sleep(for: .milliseconds(33))
            }
            self?.showing = nil
        }
    }

    /// For snapshots, which do not wait.
    func showStill(_ info: StabilizationInfo?, for id: String) { shown = id; self.info = info }
}
