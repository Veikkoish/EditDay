import EditDayCore
import Foundation

/// Graphics with more pixels, for a file larger than the project. They only go into the cache: the project keeps naming its own, and
/// `eday motion gc` removes these.
extension MotionPipeline {
    /// The files to draw instead, by cutaway. A graphic that cannot be drawn larger is a note, and the usual one is enlarged.
    func sharp(_ scale: Int, inputs: RenderInputs, projectDir: URL, progress: (@Sendable (Double) -> Void)?)
        async throws(PipelineError) -> (files: [String: URL], notes: [String]) {
        var files: [String: URL] = [:], notes: [String] = []
        let shown = Set(inputs.timeline.cutaways.map(\.id))
        let graphics = inputs.project.cutaways.filter { $0.kind == .motion && shown.contains($0.id) && inputs.cutawayAssets[$0.id] != nil }
        for (n, cutaway) in graphics.enumerated() {
            do throws(PipelineError) {
                let piece = try MotionPieces.resolve(cutaway, inputs: inputs, projectDir: projectDir, templates: templatesDirectory,
                                                     backend: renderer.backend, scale: scale)
                files[cutaway.id] = try await file(piece, id: cutaway.id, projectDir: projectDir) { progress?((Double(n) + $0) / Double(graphics.count)) }
            } catch { notes.append(try soft(cutaway.id, error)) }
        }
        return (files, notes)
    }

    func sharpBackground(_ background: ResolvedBackground, _ scale: Int, project: Project, projectDir: URL)
        async throws(PipelineError) -> (background: ResolvedBackground, note: String?) {
        guard background.kind == .motion, let wanted = project.typedBackground?.motion else { return (background, nil) }
        do throws(PipelineError) {
            let piece = try MotionPieces.resolveBackground(wanted, project: project, templates: templatesDirectory, backend: renderer.backend, scale: scale)
            let url = try await file(piece, id: "background", projectDir: projectDir, progress: nil)
            return (ResolvedBackground(kind: background.kind, url: url, loops: background.loops, crop: background.crop), nil)
        } catch { return (background, try soft("background", error)) }
    }

    private func file(_ piece: MotionPiece, id: String, projectDir: URL, progress: (@Sendable (Double) -> Void)?) async throws(PipelineError) -> URL {
        projectDir.appendingPathComponent(try await materialize(piece, id: id, projectDir: projectDir, progress: progress).asset)
    }

    private func soft(_ id: String, _ error: PipelineError) throws(PipelineError) -> String {
        if error == .motion(.cancelled) || Task.isCancelled { throw error }
        return "motion \(id) is enlarged, not drawn at this size: \(error.message)"
    }
}
