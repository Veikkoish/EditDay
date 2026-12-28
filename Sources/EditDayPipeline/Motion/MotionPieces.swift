import CryptoKit
import EditDayCore
import EditDayGraphics
import Foundation

/// A motion cutaway resolved against the current cut list: what to render and where it is cached.
public struct MotionPiece: Sendable {
    /// Project-portable spec: `htmlPath` is project-relative. This is what gets hashed.
    public var spec: MotionSpec
    /// Spec handed to the renderer: `htmlPath` absolute.
    public var renderSpec: MotionSpec
    public var hash: String
    public var notes: [String]

    public var asset: String { "\(MotionPieces.folder)/\(hash).mov" }
}

public enum MotionPieces {
    public static let folder = "assets/motion"
    public static let sourceFolder = "assets/motion/src"

    /// The spec for a motion cutaway (cues in seconds from the piece start, duration rounded to frames).
    public static func spec(for cutaway: Cutaway, inputs: RenderInputs, projectDir: URL) throws(PipelineError) -> MotionSpec {
        try resolve(cutaway, inputs: inputs, projectDir: projectDir, templates: MotionRenderers.templatesDirectory,
                    backend: MotionRenderers.defaultBackend).renderSpec
    }

    static func resolve(_ cutaway: Cutaway, inputs: RenderInputs, projectDir: URL, templates: URL?,
                        backend: String) throws(PipelineError) -> MotionPiece {
        let params = cutaway.params?.objectValue ?? [:]
        let project = inputs.project
        guard let range = cutaway.motionRange ?? TimelineBuilder.soloOutputRange(of: cutaway, project: project, words: inputs.words) else {
            throw .user("its word range is cut from the output or does not resolve")
        }
        let fps = project.format.fps
        guard fps.isFinite, fps > 0 else { throw .user("invalid project fps \(fps)") }
        let length = range.upperBound - range.lowerBound
        guard length.isFinite, (length * fps).rounded() >= 1 else {
            throw .user("Motion must last at least one frame.")
        }
        let duration = (length * fps).rounded() / fps

        let template = params["template"]?.stringValue, html = params["html"]?.stringValue
        let page: URL
        switch (template, html) {
        case (let name?, nil): page = try MotionTemplates.page(for: name, in: templates)
        case (nil, let path?): page = try bespokePage(path, projectDir: projectDir)
        default: throw .user("params need exactly one of template or html")
        }

        var values = params["values"] ?? .object([:])
        if html != nil, let schema = try MotionSettings.pageSchema(page) {
            values = MotionSettings.filled(values, schema: schema)
            let problems = MotionSettings.problems(values, schema: schema)
            guard problems.isEmpty else { throw .user(problems.prefix(5).joined(separator: "; ")) }
        }
        if let template, let templates, let schema = try MotionTemplates.schema(for: template, in: templates) {
            let problems = MotionTemplates.problems(values, schema: schema)
            guard problems.isEmpty else { throw .user(problems.prefix(5).joined(separator: "; ")) }
        }

        var cues: [String: Double] = [:], notes: [String] = []
        for (name, value) in (params["cues"]?.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let word = value["word"]?.intValue else { throw .user("cue '\(name)' needs { \"word\": N }") }
            guard let t = TimelineBuilder.outputTime(of: .word(word), project: project, words: inputs.words) else {
                notes.append("cutaway \(cutaway.id): cue \(name) dropped, word \(word) is not in the output")
                continue
            }
            // Millisecond precision keeps the hash stable against float noise.
            let relative = (min(max(t - range.lowerBound, 0), duration) * 1000).rounded() / 1000
            cues[name] = relative
        }

        let raw = params["backdrop"]?.stringValue ?? Backdrop.scrim.rawValue
        guard let backdrop = Backdrop(rawValue: raw) else { throw .user("backdrop must be scrim, solid or none") }
        let platforms: [Platform]
        do { platforms = try PlatformLoader.loadAll() } catch { throw .user("cannot load platform safe zones: \(error)") }
        // Half of a split screen: the graphic is laid out for that half, not cut out of one for the whole picture.
        let split = SplitLayout(cutaway, format: project.format)
        let size = split?.overlaySize(project.format) ?? (project.format.width, project.format.height)
        let box = split.map { SafeArea.motionBox(in: $0, captionPlacement: inputs.captionPlacement, style: inputs.style, platforms: platforms) }
            ?? SafeArea.motionBox(captionPlacement: inputs.captionPlacement, style: inputs.style, platforms: platforms)

        var spec = MotionSpec(template: template, htmlPath: html, values: values, cues: cues, safeBox: box,
                              backdrop: backdrop, width: size.0, height: size.1,
                              fps: fps, duration: duration)
        // The card's own fade would hide most of an in or out animation. With a backdrop the fade stays, for the backdrop.
        if template == "text-card", backdrop == .none {
            if cutaway.animateIn?.isDrawn == true { spec.skipStart = textCardFade }
            if cutaway.animateOut?.isDrawn == true { spec.skipEnd = textCardFade }
        }
        var renderSpec = spec
        if html != nil { renderSpec.htmlPath = page.path }
        return MotionPiece(spec: spec, renderSpec: renderSpec,
                           hash: try hash(spec: spec, page: page, backend: backend), notes: notes)
    }

    /// How long the `text-card` template takes to fade in, and to fade out.
    static let textCardFade = 0.3

    /// Allowed `background.motion.loopSeconds`.
    static let loopRange = 1.0...60.0

    /// The spec for a motion background: full canvas, no backdrop, no motion box, no cues, one loop long.
    static func resolveBackground(_ motion: ProjectBackground.Motion, project: Project, templates: URL?,
                                  backend: String) throws(PipelineError) -> MotionPiece {
        let fps = project.format.fps
        guard fps.isFinite, fps > 0 else { throw .user("invalid project fps \(fps)") }
        guard loopRange.contains(motion.loopSeconds) else {
            throw .user("loop must be \(Int(loopRange.lowerBound))–\(Int(loopRange.upperBound)) seconds")
        }
        let page = try MotionTemplates.page(for: motion.template, in: templates)
        let values = JSONValue.object(motion.params)
        if let templates, let schema = try MotionTemplates.schema(for: motion.template, in: templates) {
            let problems = MotionTemplates.problems(values, schema: schema)
            guard problems.isEmpty else { throw .user(problems.prefix(5).joined(separator: "; ")) }
        }
        let spec = MotionSpec(template: motion.template, values: values, safeBox: .full, backdrop: .none,
                              width: project.format.width, height: project.format.height, fps: fps,
                              duration: (motion.loopSeconds * fps).rounded() / fps)
        return MotionPiece(spec: spec, renderSpec: spec, hash: try hash(spec: spec, page: page, backend: backend),
                           notes: [])
    }

    /// `sha256(backend ‖ canonical JSON of the spec ‖ page bytes)`, first 12 hex characters.
    static func hash(spec: MotionSpec, page: URL, backend: String) throws(PipelineError) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            var data = Data(backend.utf8)
            data.append(0)
            data.append(try encoder.encode(spec))
            data.append(0)
            data.append(try Data(contentsOf: page))
            return String(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(12))
        } catch {
            throw .user("cannot hash the motion piece: \(error.localizedDescription)")
        }
    }

    /// Absolute URL of a project-relative bespoke page; it must be an existing file inside the project.
    static func bespokePage(_ path: String, projectDir: URL) throws(PipelineError) -> URL {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~") else {
            throw .user("params.html must be a project-relative path")
        }
        let url = projectDir.appendingPathComponent(path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw .user("page not found: \(path)") }
        guard !RenderInputs.isOutside(asset: path, projectDir: projectDir) else { throw .user("page is outside the project: \(path)") }
        return url
    }
}
