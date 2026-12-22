import EditDayCore
import EditDayGraphics
import Foundation

public struct BlenderSummary: Codable, Sendable, Equatable {
    public var version: Int
    /// The overlay, when it was placed on the timeline.
    public var id: String?
    public var source: String
    public var asset: String
    /// False when the shot already looked like this and the project was left alone.
    public var changed = true
    public var lines: [String]
}

/// Where a new shot goes on the timeline.
public enum BlenderPlacement: Sendable, Equatable {
    /// Shown while these words are spoken, also after later cuts.
    case words(ClosedRange<Int>)
    /// From the start of a word, for `seconds`.
    case word(Int, seconds: Double)
    case time(Double, seconds: Double)
    /// Only in the library.
    case library(seconds: Double)
}

extension BlenderShots {
    public struct AddRequest: Sendable {
        /// A path, or a name that fits one file.
        public var file: String
        public var placement: BlenderPlacement
        public var scene: String?
        public var subject: [String] = []
        public var shot = "orbit"
        /// `key=value`; see `BlenderShotSettings`.
        public var settings: [String] = []
        public var script: String?
        public var look = "studio"
        public var background = "dark"
        public var quality = "draft"
        /// Nil = V2, or the first free graphics lane when V2 is taken there.
        public var lane: Int?
        public var name: String?
        /// A copy of the open file with its unsaved changes.
        public var copy: String?

        public init(file: String, placement: BlenderPlacement) { self.file = file; self.placement = placement }
    }

    /// Renders a shot and puts it in the library and on the timeline, as one undo step.
    public func add(_ request: AddRequest, atVersion: Int? = nil, progress: Progress? = nil) async throws(PipelineError) -> BlenderSummary {
        let quality = try BlenderQuality.named(request.quality)
        let blend = try locate(request.file)
        let opened = try await AgentEdits(projectDir: projectDir, atVersion: atVersion).open()
        let content = opened.content, empty = content.duration <= 0
        let seconds = empty ? try Self.length(request.placement) : try Self.length(request.placement, content: content)
        let fps = opened.project.format.fps
        var recipe = BlenderRecipe(blend: portable(blend), copy: try request.copy.map { (p) throws(PipelineError) in try existing(p) }, scene: request.scene,
                                   subject: request.subject, shot: request.shot,
                                   values: try BlenderShotSettings.applying(request.settings, to: [:], shot: request.shot),
                                   script: try request.script.map { (p) throws(PipelineError) in try existing(p) },
                                   duration: (seconds * fps).rounded(.up) / fps, look: request.look, background: request.background,
                                   quality: quality.name, samples: quality.samples, step: quality.step)
        recipe.end = recipe.duration
        try BlenderShotSettings.check(recipe)
        // Asked before the minutes of rendering, and again when it is added.
        if !empty { _ = try ProjectSession.blenderLane(request.lane, for: try Self.range(request.placement, content: content), content: content) }

        let name = request.name.flatMap(Cutaway.cleanName) ?? Self.title(blend, shot: request.shot)
        let ready = recipe, format = opened.project.format
        let (made, placed) = try await tracked("Rendering \(name)", progress: progress) { (progress) async throws(PipelineError) in
            let made = try await render(ready, quality: quality, format: format, name: name, progress: progress)
            return (made, try await opened.session.addBlenderShot(made.source, placement: request.placement, lane: request.lane, name: name))
        }
        var lines: [String] = []
        if let id = placed.id, let clip = placed.clip {
            lines.append("added \(id): \"\(name)\" on \(Cutaway.laneName(clip.lane)) at \(Format.number(clip.outputStart, 2))–\(Format.number(clip.outputEnd, 2)) s, source \(placed.source) (v\(placed.version))")
            if request.lane == nil, clip.lane != -1 { lines.append("note: V2 is taken there, so it is on \(Cutaway.laneName(clip.lane))") }
        } else {
            lines.append("added source \(placed.source) \"\(name)\" to the library (v\(placed.version))" + (empty ? "; the timeline is empty" : ""))
        }
        lines += summary(made, blend: blend)
        return BlenderSummary(version: placed.version, id: placed.id, source: placed.source, asset: made.source.path, lines: lines)
    }

    func summary(_ made: Rendered, blend: URL) -> [String] {
        guard let recipe = made.source.blender else { return [] }
        let size = Format.size(made.source.display?.width, made.source.display?.height)
        let held = recipe.step > 1 ? ", every \(recipe.step == 2 ? "2nd" : recipe.step == 3 ? "3rd" : "\(recipe.step)th") frame held" : ""
        let work = made.cached ? "already rendered" : "rendered \(made.frames) frames in \(Format.number(made.seconds, 1)) s"
        return ["\(work) (\(recipe.quality), \(size), \(Format.number(made.source.duration, 2)) s\(held)): \(made.source.path)", "model: \(blend.path)"]
            + made.notes.map { "note: \($0)" }
    }

    /// Project-relative or absolute path of a file that must exist.
    func existing(_ path: String) throws(PipelineError) -> String {
        for file in [url(path), projectDir.appendingPathComponent("blender/\(path)"), paths.expand(path)] {
            var folder: ObjCBool = false
            if FileManager.default.fileExists(atPath: file.path, isDirectory: &folder), !folder.boolValue { return portable(file) }
        }
        throw .user("no file at \(path)")
    }

    static func title(_ blend: URL, shot: String) -> String {
        let shots = ["push": "push-in", "explode": "exploded view", "buildup": "build-up", "file": "animation", "custom": "shot"]
        return "\(blend.deletingPathExtension().lastPathComponent) \(shots[shot] ?? shot)"
    }

    /// Length without a timeline to measure words on.
    private static func length(_ placement: BlenderPlacement) throws(PipelineError) -> Double {
        switch placement {
        case .words: throw .user("the timeline is empty; give --duration")
        case .word(_, let seconds), .time(_, let seconds), .library(let seconds): seconds
        }
    }

    static func length(_ placement: BlenderPlacement, content: SessionContent) throws(PipelineError) -> Double {
        switch placement {
        case .library(let seconds): return seconds
        default:
            guard let range = try range(placement, content: content) else { return 0 }
            return range.upperBound - range.lowerBound
        }
    }

    /// Output seconds a placement covers now; nil for the library.
    static func range(_ placement: BlenderPlacement, content: SessionContent) throws(PipelineError) -> ClosedRange<Double>? {
        func word(_ index: Int) throws(PipelineError) -> TranscriptWord {
            guard content.transcript.indices.contains(index) else {
                throw .user(content.transcript.isEmpty ? "no transcript; run eday transcribe" : "word \(index) is outside 0–\(content.transcript.count - 1)")
            }
            return content.transcript[index]
        }
        func timed(_ start: Double, _ seconds: Double) throws(PipelineError) -> ClosedRange<Double> {
            guard start.isFinite, seconds.isFinite, start >= 0, seconds > 0, start < content.duration else {
                throw .user("the start must be on the timeline (0–\(Format.number(content.duration, 2)) s) and the duration above 0")
            }
            return start...min(content.duration, start + seconds)
        }
        switch placement {
        case .library: return nil
        case .time(let start, let seconds): return try timed(start, seconds)
        case .word(let index, let seconds):
            guard let start = try word(index).outputStart else { throw .user("word \(index) is cut from the video") }
            return try timed(start, seconds)
        case .words(let range):
            _ = try word(range.lowerBound); _ = try word(range.upperBound)
            var project = content.inputs.project
            project.cutaways = [Cutaway(id: "new", start: .word(range.lowerBound), end: .word(range.upperBound), kind: .video, asset: "new.mov")]
            let built = TimelineBuilder.buildDetailed(project: project, words: content.inputs.words, captions: nil, style: content.inputs.style)
            guard let clip = built.timeline.cutaways.first(where: { $0.id == "new" }) else {
                throw .user("words \(range.lowerBound)–\(range.upperBound) are not on the timeline")
            }
            return clip.outputStart...clip.outputEnd
        }
    }
}
