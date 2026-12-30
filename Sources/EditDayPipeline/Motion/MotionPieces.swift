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
                        backend: String, scale: Int? = nil) throws(PipelineError) -> MotionPiece {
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
        var page: URL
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
        // Half of a split screen: the graphic is laid out for that half, not cut out of one for the whole picture.
        let split = SplitLayout(cutaway, format: project.format)
        var size = split?.overlaySize(project.format) ?? (project.format.width, project.format.height)
        var box = SafeArea.motionBox(in: split, captionPlacement: inputs.captionPlacement, style: inputs.drawnStyle, zones: inputs.zones)
        // A page that places everything itself was made for this size.
        if let own = cutaway.ownSize { (size, box) = ((own.width, own.height), .full) }
        let isCard = template == TextCard.template, typing = TextCard.typing(cutaway, duration: duration)
        let isBox = isCard && (typing != nil || TextCard.hasOwnBox(params))
        if isCard { values = textCardValues(values, shape: project.format.aspect) }
        if isBox {
            values = TextCard.pageValues(values, params: params, safeBox: box)
            page = try MotionTemplates.page(for: TextCard.boxPage, in: templates, inner: true)
        }

        var spec = MotionSpec(template: template, htmlPath: html, values: values, cues: cues, safeBox: box,
                              backdrop: backdrop, width: size.0, height: size.1,
                              fps: fps, duration: duration)
        if isBox { spec.page = TextCard.boxPage }
        // The card's own fade would hide most of an in or out animation. With a backdrop the fade stays, for the backdrop.
        // Without an animation it stays only on cards from before "None" meant none.
        if isCard {
            func skips(_ end: OverlayEnd) -> Bool {
                cutaway[animation: end]?.isDrawn == true ? backdrop == .none : TextCard.isPlain(params, end)
            }
            if skips(.in) { spec.skipStart = textCardFade }
            if skips(.out) { spec.skipEnd = textCardFade }
            if let typing, var all = spec.values.objectValue {
                // In the page's own time, which begins before the movie when its fade is left out.
                all[MotionSpec.typeStart] = .number(typing.start + (spec.skipStart ?? 0))
                all[MotionSpec.typeSeconds] = .number(typing.seconds)
                spec.values = .object(all)
            }
        }
        spec.scale = scale
        var renderSpec = spec
        if html != nil { renderSpec.htmlPath = page.path }
        return MotionPiece(spec: spec, renderSpec: renderSpec,
                           hash: try hash(spec: spec, page: page, backend: backend), notes: notes)
    }

    /// The card's `size` is meant for 1080 pixels of width. In a wide video that is the height, so the letters are as big as in any other
    /// shape. Done here, not in the template, whose cards of upright videos would all be drawn again.
    static func textCardValues(_ values: JSONValue, shape: Double) -> JSONValue {
        guard shape > 1, var all = values.objectValue else { return values }
        let size = all["size"]?.doubleValue ?? 96
        all["size"] = .number((size / shape * 100).rounded() / 100)
        return .object(all)
    }

    /// Whether an own page lays itself out for the size it is given: those that do go by the safe box.
    static func adapts(_ cutaway: Cutaway, projectDir: URL) -> Bool {
        guard let path = cutaway.params?["html"]?.stringValue, let page = try? bespokePage(path, projectDir: projectDir),
              let text = try? String(contentsOf: page, encoding: .utf8) else { return true }
        return text.contains("safeBox")
    }

    /// A page that has been rewritten to lay itself out no longer needs the size it was made for.
    static func forgetOwnSizes(_ project: inout Project, projectDir: URL) {
        for i in project.cutaways.indices where project.cutaways[i].ownSize != nil && adapts(project.cutaways[i], projectDir: projectDir) {
            project.cutaways[i].setOwnSize(nil, in: project.format)
        }
    }

    /// How long the `text-card` template takes to fade in, and to fade out.
    static let textCardFade = 0.3

    /// Allowed `background.motion.loopSeconds`.
    static let loopRange = 1.0...60.0

    /// The spec for a motion background: full canvas, no backdrop, no motion box, no cues, one loop long.
    static func resolveBackground(_ motion: ProjectBackground.Motion, project: Project, templates: URL?,
                                  backend: String, scale: Int? = nil) throws(PipelineError) -> MotionPiece {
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
        var spec = MotionSpec(template: motion.template, values: values, safeBox: .full, backdrop: .none,
                              width: project.format.width, height: project.format.height, fps: fps,
                              duration: (motion.loopSeconds * fps).rounded() / fps)
        spec.scale = scale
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
