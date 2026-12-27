import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// The Blender renders going on, whether this app or an agent's `eday` started them, for the top bar.
@MainActor @Observable
final class BlenderJobsModel {
    static let shared = BlenderJobsModel(paths: EditDayPaths())

    private(set) var jobs: [BlenderJob] = []
    private var cancelling: Set<String> = []
    /// Projects this app is rendering for, from the click on: the board is only read every other second.
    private var rendering: Set<String> = []
    @ObservationIgnored private let board: BlenderJobBoard
    @ObservationIgnored private var watching: Task<Void, Never>?

    init(paths: EditDayPaths) { board = BlenderJobBoard(paths: paths) }

    var items: [WorkItem] { jobs.map { Self.item($0, cancelling: cancelling.contains($0.id)) } }

    func isRendering(in directory: URL) -> Bool { rendering.contains(directory.path) || jobs.contains { $0.project == directory.path } }

    /// Renders this app started; those of an agent's `eday` go on without it.
    var isRenderingHere: Bool { !rendering.isEmpty }

    /// Keeps `directory` marked as rendering while `body` runs.
    func render<T>(in directory: URL, _ body: () async throws(PipelineError) -> T) async throws(PipelineError) -> T {
        rendering.insert(directory.path)
        defer { rendering.remove(directory.path) }
        return try await body()
    }

    func start() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await refresh()
                try? await Task.sleep(for: .seconds(jobs.isEmpty ? 2 : 1))
            }
        }
    }

    func cancel(_ id: String) {
        cancelling.insert(id)
        board.cancel(id)
    }

    private func refresh() async {
        let board = board
        let now = await Task.detached { board.running() }.value
        if now != jobs { jobs = now }
        if !cancelling.isEmpty { cancelling.formIntersection(now.map(\.id)) }
    }

    static func item(_ job: BlenderJob, cancelling: Bool = false) -> WorkItem {
        let project = URL(fileURLWithPath: job.project).lastPathComponent
        let left = job.secondsLeft.map { $0 < 60 ? "less than a minute left" : "about \(Int(($0 / 60).rounded())) min left" }
        // Queued, it says so in the bar; what it will render is in the tooltip.
        let title = cancelling ? "Cancelling Blender render" : job.isWaiting ? "Waiting for Blender" : job.title
        return WorkItem(id: job.id, title: title, fraction: job.fraction > 0 ? job.fraction : nil,
                        detail: [title == job.title ? nil : job.title, job.isWaiting ? nil : job.step, left, project].compactMap(\.self).joined(separator: " · "),
                        cancelTitle: cancelling ? nil : "Cancel “\(job.title)”")
    }
}

/// Rendering a placed Blender shot again from its clip menu.
extension TimelineModel {
    /// The Blender source a clip shows; nil for every other clip.
    func blenderSource(_ target: PrecisionTarget) -> String? {
        guard let project = project?.content.inputs.project else { return nil }
        switch target {
        case .graphic(let id):
            let asset = project.cutaways.first { $0.id == id }?.asset
            return project.sources.first { $0.blender != nil && $0.path == asset }?.id
        case .picture(let id):
            let source = TimelineBuilder.effectiveCuts(project).first { $0.id == id }?.source
            return project.sources.first { $0.blender != nil && $0.id == source }?.id
        case .caption, .audio: return nil
        }
    }

    /// Renders the shot from the model as it is saved now, at the same quality, and swaps it in. Progress comes from the board.
    func renderAgain(_ source: String) { renderShot(BlenderShots.RenderRequest(id: source)) }

    /// Renders a shot with `request` applied and swaps it in. `done` runs when it is in the project.
    func renderShot(_ request: BlenderShots.RenderRequest, done: (@MainActor () -> Void)? = nil) {
        guard let project else { return }
        let shots = BlenderShots(projectDir: project.directory, paths: EditDayPaths())
        project.statusLine = "Starting Blender…"
        let directory = project.directory
        Task { [weak project] in
            do throws(PipelineError) {
                let result = try await BlenderJobsModel.shared.render(in: directory) { () async throws(PipelineError) in
                    try await shots.render(request)
                }
                done?()
                project?.statusLine = result.changed ? "Rendered again. ⌘Z undoes it." : "Already up to date with the model"
            } catch where error == .blender(.cancelled) {
                project?.statusLine = "Render cancelled"
            } catch {
                project?.statusLine = nil
                project?.errorMessage = error.message
            }
        }
    }
}
