import EditDayCore
import Foundation

extension BlenderShots {
    /// A change to a shot that is already in the project. Nil fields stay as they are.
    public struct RenderRequest: Sendable {
        /// A source, or a clip that shows it.
        public var id: String
        public var settings: [String] = []
        public var subject: [String]?
        public var shot: String?
        public var script: String?
        public var look: String?
        public var background: String?
        public var duration: Double?
        /// Nil = the shot's own quality, or a draft when the picture changes.
        public var quality: String?
        /// Samples per frame instead of those of the quality.
        public var samples: Int?
        public init(id: String) { self.id = id }
    }

    /// A request worked out against the project as it is.
    struct Change: Sendable {
        var opened: AgentEdits.Opened
        var old: Source
        var recipe: BlenderRecipe
        var quality: BlenderQuality
        /// Nil = the whole shot.
        var range: Range<Int>?
    }

    /// Renders a shot again, better or changed, and puts it where the old render is. One undo step.
    public func render(_ request: RenderRequest, atVersion: Int? = nil, progress: Progress? = nil) async throws(PipelineError) -> BlenderSummary {
        let asked = try await change(request, atVersion: atVersion)  // refused now, not after a wait
        let title = Self.title(of: asked.old, in: asked.opened.project)
        let (change, made, saved) = try await tracked("Rendering \(title)", progress: progress) { (progress) async throws(PipelineError) in
            // Worked out again: the render it waited for may have changed this very shot.
            let change = try await self.change(request, atVersion: nil)
            let made = try await render(change.recipe, quality: change.quality, frames: change.range, format: change.opened.project.format,
                                        name: Self.name(of: change.old), progress: progress)
            guard made.source.path != change.old.path else { return (change, made, ProjectSnapshot?.none) }
            return (change, made, try await change.opened.session.replaceBlenderShot(change.old, with: made.source))
        }
        let old = change.old, model = url(change.recipe.blend)
        guard let saved else {
            return BlenderSummary(version: change.opened.base.version, id: nil, source: old.id, asset: old.path, changed: false,
                                  lines: ["nothing changed: \(old.id) already shows this render"] + summary(made, blend: model))
        }
        let clips = saved.project.cutaways.filter { $0.asset == made.source.path }.map(\.id)
        let line = "replaced \(old.id)" + (clips.isEmpty ? "" : ", shown by \(clips.joined(separator: ", "))") + " (v\(saved.version))"
        return BlenderSummary(version: saved.version, id: clips.first, source: old.id, asset: made.source.path, lines: [line] + summary(made, blend: model))
    }

    func change(_ request: RenderRequest, atVersion: Int?) async throws(PipelineError) -> Change {
        let opened = try await AgentEdits(projectDir: projectDir, atVersion: atVersion).open()
        let old = try Self.source(request.id, in: opened.project)
        guard let before = old.blender else { throw .user("\(request.id) is not a Blender shot") }
        var recipe = before
        if let shot = request.shot { recipe.shot = shot; if shot != "custom" { recipe.script = nil } }
        if let script = request.script { recipe.script = try existing(script) }
        if let subject = request.subject { recipe.subject = subject }
        if let look = request.look { recipe.look = look }
        if let background = request.background { recipe.background = background }
        let fps = opened.project.format.fps
        if let duration = request.duration { recipe.duration = (duration * fps).rounded(.up) / fps }
        recipe.values = try BlenderShotSettings.applying(request.settings, to: recipe.values, shot: recipe.shot)
        let again = request.quality == nil && recipe.isSameShot(as: before)
        var quality = try BlenderQuality.named(request.quality ?? (again ? before.quality : "draft"))
        var range: Range<Int>?
        if again {  // As a run left it: its samples, and only the part it rendered, or more if a clip shows more by now.
            (quality.samples, quality.step) = (before.samples, before.step)
            let has = before.frames(fps: fps), uses = BlenderUse.all(of: old, project: opened.project, timeline: opened.content.timeline)
            let shown = uses.isEmpty ? has : BlenderUse.frames(for: uses, recipe: before, fps: fps, handles: 0)
            range = min(has.lowerBound, shown.lowerBound)..<max(has.upperBound, shown.upperBound)
        }
        if let samples = request.samples {
            guard BlenderQuality.sampleRange.contains(samples) else {
                throw .user("samples must be from \(BlenderQuality.sampleRange.lowerBound) to \(BlenderQuality.sampleRange.upperBound)")
            }
            quality.samples = samples
        }
        recipe.samples = quality.samples
        recipe.step = quality.step
        try BlenderShotSettings.check(recipe)
        return Change(opened: opened, old: old, recipe: recipe, quality: quality, range: range)
    }

    static func source(_ id: String, in project: Project) throws(PipelineError) -> Source {
        if let source = project.sources.first(where: { $0.id == id && $0.blender != nil }) { return source }
        if let clip = project.cutaways.first(where: { $0.id == id }), let source = project.sources.first(where: { $0.path == clip.asset }) { return source }
        guard let source = project.sources.first(where: { $0.id == id }) else { throw .user("no source or clip '\(id)'") }
        return source
    }

    /// The file name without its hash, so all renders of a shot are called the same.
    static func name(of source: Source) -> String {
        let file = URL(fileURLWithPath: source.path).deletingPathExtension().lastPathComponent
        guard let hash = source.blender?.hash, file.hasSuffix("-" + hash) else { return file }
        return String(file.dropLast(hash.count + 1))
    }
}
