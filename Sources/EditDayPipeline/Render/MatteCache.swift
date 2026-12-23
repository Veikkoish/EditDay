import EditDayCore
import EditDayMedia
import EditDayVision
import Foundation
import Synchronization

/// Person mattes of a cutout (layout C) project: one per source, `assets/matte/<content hash>-<level>.mov`,
/// generated once over the whole source (independent of cuts) by `PersonMatte`. `eday render` ensures them; preview
/// and stills only use files that already exist (and otherwise draw plain A).
public enum MatteCache {
    public static let folder = "assets/matte"
    /// Spike verdict (experiments/07-cutout/spike): accurate is deterministic, 152 s and 21 MB for SIM.
    public static let level: MatteLevel = .accurate

    /// Project-relative matte path for `source`, keyed on its content hash (`mediaId`), or nil without a usable one.
    public static func path(for source: Source, level: MatteLevel = level) -> String? {
        let raw = source.mediaId.split(separator: ":").last.map(String.init) ?? source.mediaId
        let key = String(raw.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(16))
        guard !key.isEmpty else { return nil }
        return "\(folder)/\(key)-\(level.rawValue).mov"
    }

    /// Sources the timeline draws, each with its matte file (whether or not it exists yet).
    static func wanted(_ inputs: RenderInputs, projectDir: URL) -> [(id: String, source: URL, matte: URL)] {
        var seen = Set<String>()
        let required = inputs.timeline.sectionMatteSources
        return inputs.timeline.segments.filter {
            inputs.project.layout == .cutout || required.contains($0.sourceId)
        }.map(\.sourceId).filter { seen.insert($0).inserted }.compactMap { id in
            guard let src = inputs.project.sources.first(where: { $0.id == id }), let path = path(for: src),
                  let url = inputs.sources[id] else { return nil }
            return (id, url, projectDir.appendingPathComponent(path))
        }
    }

    /// Mattes that exist now (preview, stills). Never generates.
    public static func existing(_ inputs: RenderInputs, projectDir: URL) -> [String: URL] {
        guard !RenderInputs.isOutside(asset: folder, projectDir: projectDir) else { return [:] }
        var out: [String: URL] = [:]
        for w in wanted(inputs, projectDir: projectDir) where FileManager.default.fileExists(atPath: w.matte.path) {
            out[w.id] = w.matte
        }
        return out
    }

    /// Generates missing mattes (with progress per source), then returns what exists. A source whose matte cannot be
    /// made is a note (its frames render as plain A). Cancellation throws `.render(.cancelled)`.
    public static func ensure(_ inputs: RenderInputs, projectDir: URL,
                              progress: (@Sendable (String) -> Void)? = nil,
                              fraction: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError)
        -> (mattes: [String: URL], notes: [String])
    {
        try MotionPipeline.prepareFolder(projectDir: projectDir, subfolder: folder)
        var notes: [String] = []
        let missing = wanted(inputs, projectDir: projectDir).filter { !FileManager.default.fileExists(atPath: $0.matte.path) }
        for (n, w) in missing.enumerated() {
            progress?("matte \(w.id): segmenting \(w.source.lastPathComponent)")
            let id = w.id
            let lastStep = Mutex(-1)
            do throws(VisionError) {
                let report = try await MatteJobs.shared.generate(source: w.source, to: w.matte, progress: { done in
                    fraction?((Double(n) + done) / Double(missing.count))
                    guard let progress else { return }
                    let step = Int(done * 10)
                    if lastStep.withLock({ old in defer { old = max(old, step) }; return step > old }) {
                        progress("matte \(id): \(step * 10)%")
                    }
                })
                if report.isEmpty { notes.append("no person found in \(w.source.lastPathComponent): a cutout shows only its background there") }
                progress?("matte \(id): \(report.frames) frames in \(Int(report.wallSeconds)) s")
            } catch {
                if Task.isCancelled { throw .render(.cancelled) }
                notes.append("matte for source \(id) not made (plain A): \(error.localizedDescription)")
            }
        }
        if Task.isCancelled { throw .render(.cancelled) }
        return (existing(inputs, projectDir: projectDir), notes)
    }

    /// The compositor input for a cutout project, or nil without mattes. Sections supply their own background.
    static func cutoutInput(background: ResolvedBackground?, mattes: [String: URL]) -> CutoutInput? {
        guard !mattes.isEmpty else { return nil }
        guard let background else { return CutoutInput(mattes: mattes, background: nil) }
        let bg: CutoutInput.Background = background.kind == .image
            ? .still : .video(url: background.url, loops: background.loops, crop: background.crop)
        return CutoutInput(mattes: mattes, background: bg)
    }
}
