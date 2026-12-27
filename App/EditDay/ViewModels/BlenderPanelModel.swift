import AppKit
import EditDayCore
import EditDayPipeline
import Observation

/// What is being tried out in the Blender panel. Lives with the project, so it is still there when the panel opens again.
@MainActor @Observable
final class BlenderPanelModel {
    struct Preview {
        var image: CGImage
        var time: Double
        var seconds: Double
        /// What it was made with; a later change leaves the picture up, marked as earlier.
        var values: BlenderShotDraft.Values
    }

    /// The shot (source id) on show.
    var chosen: String?
    private var drafts: [String: BlenderShotDraft] = [:]
    private(set) var previews: [String: Preview] = [:]
    private var times: [String: Double] = [:]
    /// The shot a frame is being made of.
    private(set) var making: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func draft(_ id: String) -> BlenderShotDraft { drafts[id] ?? BlenderShotDraft() }
    func change(_ id: String, _ edit: (inout BlenderShotDraft) -> Void) { edit(&drafts[id, default: BlenderShotDraft()]) }
    func reset(_ id: String) { drafts[id] = nil }

    func time(_ id: String, _ recipe: BlenderRecipe) -> Double { min(times[id] ?? recipe.duration / 2, recipe.duration) }
    func setTime(_ id: String, _ time: Double) { times[id] = time }

    func makeFrame(_ id: String, recipe: BlenderRecipe, project: ProjectModel) {
        task?.cancel()
        making = id
        let draft = draft(id), values = draft.values(recipe), time = time(id, recipe)
        let shots = BlenderShots(projectDir: project.directory, paths: EditDayPaths())
        let job = project.work.begin("Blender test frame") { [weak self] in self?.cancelFrame() }
        task = Task { [weak self, weak project] in
            defer { project?.work.end(job) }
            do throws(PipelineError) {
                let frame = try await shots.frame(draft.frameRequest(id, recipe: recipe), at: time)
                guard !Task.isCancelled, let self else { return }
                making = nil
                // Read as data: every frame of a shot has the same file name.
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: frame.path)), let image = NSBitmapImageRep(data: data)?.cgImage else { return }
                previews[id] = Preview(image: image, time: frame.time, seconds: frame.seconds, values: values)
            } catch {
                guard !Task.isCancelled, let self else { return }
                making = nil
                if error != .blender(.cancelled) { project?.errorMessage = error.message }
            }
        }
    }

    func cancelFrame() {
        task?.cancel()
        making = nil
    }

    func render(_ id: String, recipe: BlenderRecipe, project: ProjectModel) {
        let draft = draft(id)
        project.timeline.renderShot(draft.request(id, recipe: recipe)) { [weak self] in
            // Changed again meanwhile: keep that.
            if self?.drafts[id] == draft { self?.drafts[id] = nil }
        }
    }

    /// For snapshots: the shot `source`, with the last frame made of it by `eday`.
    func showStill(_ project: ProjectModel, source: String?) {
        let sources = project.content.inputs.project.sources.filter { $0.blender != nil }
        guard let shown = sources.first(where: { source == nil || $0.id == source }), let recipe = shown.blender else { return }
        chosen = shown.id
        let folder = project.directory.appendingPathComponent("derived/blender")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let file = files.first(where: { $0.lastPathComponent.hasSuffix("-frame.png") }), let data = try? Data(contentsOf: file),
              let image = NSBitmapImageRep(data: data)?.cgImage else { return }
        previews[shown.id] = Preview(image: image, time: recipe.duration / 2, seconds: 1.5, values: draft(shown.id).values(recipe))
    }
}
