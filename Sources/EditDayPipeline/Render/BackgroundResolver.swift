import EditDayCore
import EditDayGraphics
import Foundation

/// The background of a cutout project, resolved to a file that exists inside the project.
public struct ResolvedBackground: Sendable {
    public let kind: RenderTimeline.Background.Kind
    public let url: URL
    public let loops: Bool
    public let crop: NormalizedRect?

    public init(kind: RenderTimeline.Background.Kind, url: URL, loops: Bool, crop: NormalizedRect? = nil) {
        self.kind = kind; self.url = url; self.loops = loops; self.crop = crop
    }
}

/// Turns `project.background` into a `ResolvedBackground`. Every "no background" outcome other than a non-cutout
/// layout comes with a note; the render then shows the plain A roll.
public enum BackgroundResolver {
    public typealias Result = (background: ResolvedBackground?, notes: [String])

    /// For `eday render`: materializes a motion background if needed (recording its filename in `background.asset`);
    /// returns nil (+ a note through `progress`) for a missing/escaping asset. Only cancellation is thrown for
    /// render failures.
    public static func resolve(_ project: Project, projectDir: URL, motion: MotionPipeline,
                               progress: (@Sendable (String) -> Void)?) async throws(PipelineError) -> ResolvedBackground? {
        let result = try await resolveWithNotes(project, projectDir: projectDir, motion: motion, progress: progress)
        for note in result.notes { progress?(note) }
        return result.background
    }

    /// `resolve` with the notes returned instead of sent through `progress`.
    public static func resolveWithNotes(_ project: Project, projectDir: URL, motion: MotionPipeline,
                                        progress: (@Sendable (String) -> Void)? = nil)
        async throws(PipelineError) -> Result {
        guard project.layout == .cutout else { return (nil, []) }
        guard let spec = project.typedBackground, spec.knownKind == .motion else {
            return existing(project, projectDir: projectDir)
        }
        guard let wanted = spec.motion else { return (nil, ["background: motion has no template"]) }
        let piece: MotionPiece
        let rendered: MotionPieceResult
        do throws(PipelineError) {
            piece = try MotionPieces.resolveBackground(wanted, project: project, templates: motion.templatesDirectory,
                                                       backend: motion.renderer.backend)
            rendered = try await motion.materialize(piece, id: "background", projectDir: projectDir,
                                                    progress: progress.map { p in
                { @Sendable fraction in p("background: rendering \(Int(fraction * 100))%") }
            })
        } catch {
            if error == .motion(.cancelled) { throw error }
            return (nil, ["background not rendered: \(error.message)"])
        }
        if Task.isCancelled { throw .motion(.cancelled) }
        var notes: [String] = []
        if spec.asset != rendered.asset {
            notes += try record(rendered.asset, for: wanted, projectDir: projectDir)
        }
        let file = check(rendered.asset, projectDir: projectDir)
        if let note = file.note { return (nil, notes + [note]) }
        return (ResolvedBackground(kind: .motion, url: file.url, loops: true), notes)
    }

    /// For preview and stills: never renders and never writes. A motion background uses the cached file for its
    /// current hash, else the recorded asset.
    public static func existing(_ project: Project, projectDir: URL) -> Result {
        guard project.layout == .cutout else { return (nil, []) }
        guard let spec = project.typedBackground else {
            return (nil, ["layout is cutout but no background is set (eday background set)"])
        }
        guard let kind = spec.knownKind else { return (nil, ["background: unknown kind '\(spec.kind)'"]) }
        var asset = spec.asset
        if kind == .motion, let wanted = spec.motion,
           let piece = try? MotionPieces.resolveBackground(wanted, project: project,
                                                           templates: MotionRenderers.templatesDirectory,
                                                           backend: MotionRenderers.defaultBackend),
           FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(piece.asset).path) {
            asset = piece.asset
        }
        guard let asset, !asset.isEmpty else {
            return (nil, [kind == .motion ? "background: motion is not rendered yet (eday render)" : "background: no asset set"])
        }
        let file = check(asset, projectDir: projectDir)
        if let note = file.note { return (nil, [note]) }
        var notes: [String] = []
        var crop: NormalizedRect?
        if kind != .motion {
            let probe = RenderTimeline.Cutaway(id: "background", kind: kind.rawValue, asset: asset, outputStart: 0,
                                               outputEnd: 0, crop: spec.crop)
            crop = probe.validCrop
            if spec.crop != nil, crop == nil { notes.append("background: crop ignored (must lie inside 0–1)") }
        }
        return (ResolvedBackground(kind: kind, url: file.url, loops: kind != .image, crop: crop), notes)
    }

    static func check(_ asset: String, projectDir: URL) -> (url: URL, note: String?) {
        let url = projectDir.appendingPathComponent(asset)
        if RenderInputs.isOutside(asset: asset, projectDir: projectDir) {
            return (url, "background: asset is outside the project: \(asset)")
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return (url, "background: asset missing: \(asset)") }
        return (url, nil)
    }

    /// Stamps the rendered filename into `background.asset` (so MotionGC keeps it), unless the background was
    /// edited while we rendered.
    static func record(_ asset: String, for rendered: ProjectBackground.Motion,
                       projectDir: URL) throws(PipelineError) -> [String] {
        var notes: [String] = []
        let store = ProjectStore(directory: projectDir)
        _ = try wrapStore { () throws(StoreError) in
            try store.mutate(command: "background render") { p in
                notes = []
                guard var current = p.typedBackground, current.knownKind == .motion, current.motion == rendered else {
                    notes.append("background changed while rendering; run eday render again")
                    return "background render: nothing to record"
                }
                current.asset = asset
                p.typedBackground = current
                return "rendered motion background"
            }
        }
        return notes
    }
}
