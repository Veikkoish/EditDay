import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayGraphics
import Foundation

/// Renders a draft without saving project.json or adding history/cache assets to the project.
public enum TextCardPreview {
    static func spec(cutaway: Cutaway, params: JSONValue, inputs: RenderInputs, projectDir: URL) throws(PipelineError) -> MotionSpec {
        guard cutaway.kind == .motion, params["template"]?.stringValue == "text-card" else {
            throw .user("Only text cards can be previewed here.")
        }
        var draft = cutaway
        draft.params = params
        var spec = try MotionPieces.resolve(draft, inputs: inputs, projectDir: projectDir,
            templates: MotionRenderers.templatesDirectory, backend: MotionRenderers.defaultBackend).renderSpec
        (spec.width, spec.height) = (spec.width / 8 * 2, spec.height / 8 * 2)
        spec.duration = 0.8
        spec.fps = 15
        return spec
    }

    public static func image(cutaway: Cutaway, params: JSONValue, inputs: RenderInputs, projectDir: URL) async throws(PipelineError) -> CGImage {
        let spec = try spec(cutaway: cutaway, params: params, inputs: inputs, projectDir: projectDir)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-text-draft-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        catch { throw .user("Cannot create draft preview: " + error.localizedDescription) }
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("draft.mov")
        do { _ = try await MotionRenderers.default().render(spec, to: url, progress: nil) }
        catch { throw .motion(error) }
        if Task.isCancelled { throw .motion(.cancelled) }
        do {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            return try await generator.image(at: CMTime(seconds: 0.4, preferredTimescale: 600)).image
        } catch { throw .user("Cannot read draft preview: " + error.localizedDescription) }
    }
}
