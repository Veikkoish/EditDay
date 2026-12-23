import EditDayCore
import EditDayGraphics
import Foundation

public struct BackgroundSummary: Codable, Sendable, Equatable {
    public var layout: String
    public var background: JSONValue?
    public var version: Int
    public var lines: [String]
}

/// `eday layout set` and `eday background set | clear | show`. Each change is one history version.
public struct BackgroundEdit: Sendable {
    public enum Request: Sendable {
        case image(path: String, crop: String?)
        case video(path: String, crop: String?)
        case motion(template: String, params: [String], loopSeconds: Double)
    }

    public var paths: EditDayPaths
    let templatesDirectory: URL?

    public init(paths: EditDayPaths) {
        self.init(paths: paths, templatesDirectory: MotionRenderers.templatesDirectory)
    }

    init(paths: EditDayPaths, templatesDirectory: URL?) {
        self.paths = paths; self.templatesDirectory = templatesDirectory
    }

    public func setLayout(_ name: String, projectDir: URL) throws(PipelineError) -> BackgroundSummary {
        let layout: LayoutKind
        switch name {
        case "ab", "ab-roll": layout = .abRoll
        case "cutout": layout = .cutout
        default: throw .user("unknown layout '\(name)' (use ab or cutout)")
        }
        let store = ProjectStore(directory: projectDir)
        var project = try wrapStore { () throws(StoreError) in try store.load() }
        guard project.layout != layout else {
            return summary(project, ["layout is already \(layout) (v\(project.version))"])
        }
        project = try wrapStore { () throws(StoreError) in
            try store.mutate(command: "layout set") { p in
                p.layout = layout
                return "layout \(layout)"
            }
        }
        var lines = ["layout set to \(layout) (v\(project.version))"]
        if layout == .cutout, project.typedBackground == nil { lines.append("note: no background yet; run eday background set") }
        return summary(project, lines)
    }

    public func set(_ request: Request, projectDir: URL) throws(PipelineError) -> BackgroundSummary {
        let store = ProjectStore(directory: projectDir)
        let current = try wrapStore { () throws(StoreError) in try store.load() }
        var created: [URL] = []
        var next: ProjectBackground
        switch request {
        case .image(let path, let crop):
            let rect = try Self.parseCrop(crop)
            let asset = try place(path, kind: "photo", projectDir: projectDir, created: &created)
            next = ProjectBackground(kind: .image, asset: asset, crop: rect)
        case .video(let path, let crop):
            let rect = try Self.parseCrop(crop)
            let asset = try place(path, kind: "video", projectDir: projectDir, created: &created)
            next = ProjectBackground(kind: .video, asset: asset, crop: rect)
        case .motion(let template, let params, let loop):
            let motion = ProjectBackground.Motion(template: template, params: try Self.parseParams(params), loopSeconds: loop)
            // Validates template, params and loop now; the render itself happens in `eday render`.
            _ = try MotionPieces.resolveBackground(motion, project: current, templates: templatesDirectory, backend: "validate")
            next = ProjectBackground(kind: .motion, motion: motion)
        }
        let project: Project
        do {
            let replacement = next
            project = try store.mutate(command: "background set") { p in
                var value = replacement
                value.extras = p.typedBackground?.extras ?? [:]
                p.typedBackground = value
                return "background \(value.kind)"
            }
        } catch {
            for url in created { try? FileManager.default.removeItem(at: url) }
            throw .store(error)
        }
        var lines = ["background set to \(describe(project)) (v\(project.version))"]
        if project.layout != .cutout { lines.append("note: layout is \(project.layout); run eday layout set cutout to see it") }
        if next.knownKind == .motion { lines.append("note: the motion background renders on the next eday render") }
        return summary(project, lines)
    }

    public func clear(projectDir: URL) throws(PipelineError) -> BackgroundSummary {
        let store = ProjectStore(directory: projectDir)
        var project = try wrapStore { () throws(StoreError) in try store.load() }
        guard project.background != nil, project.background != .null else {
            return summary(project, ["no background to clear (v\(project.version))"])
        }
        project = try wrapStore { () throws(StoreError) in
            try store.mutate(command: "background clear") { p in
                p.background = nil
                return "background cleared"
            }
        }
        return summary(project, ["background cleared (v\(project.version)); asset files were kept"])
    }

    public func show(projectDir: URL) throws(PipelineError) -> BackgroundSummary {
        let project = try wrapStore { () throws(StoreError) in try ProjectStore(directory: projectDir).load() }
        var lines = ["layout: \(project.layout)", "background: \(describe(project))"]
        var probe = project
        probe.layout = .cutout
        if project.background != nil, project.background != .null {
            lines += BackgroundResolver.existing(probe, projectDir: projectDir).notes.map { "note: \($0)" }
            if project.layout != .cutout { lines.append("note: not drawn while the layout is \(project.layout)") }
        }
        return summary(project, lines)
    }

    func describe(_ project: Project) -> String {
        guard let b = project.typedBackground else {
            return project.background == nil || project.background == .null ? "none" : "unreadable"
        }
        if let m = b.motion, b.knownKind == .motion {
            return "motion \(m.template), \(Format.number(m.loopSeconds, 1)) s loop" + (b.asset.map { ", \($0)" } ?? "")
        }
        return "\(b.kind) \(b.asset ?? "(no asset)")"
    }

    func summary(_ project: Project, _ lines: [String]) -> BackgroundSummary {
        BackgroundSummary(layout: project.layout.rawValue, background: project.background,
                          version: project.version, lines: lines)
    }

    /// Project-relative path of the file, copied into `assets/background/` when it comes from outside.
    func place(_ path: String, kind: String, projectDir: URL, created: inout [URL]) throws(PipelineError) -> String {
        let edit = CutawayEdit(paths: paths)
        let file = try edit.locate(path, projectDir: projectDir)
        try CutawayEdit.checkOpens(file, kind: try CutawayEdit.kind(of: file, explicit: kind))
        let placed = try edit.place(file, kind: "background", projectDir: projectDir)
        let url = projectDir.appendingPathComponent(placed.relative)
        if placed.copied { created.append(url) }
        do {
            guard !RenderInputs.isOutside(asset: placed.relative, projectDir: projectDir) else {
                throw PipelineError.user("\(path) resolves outside the project")
            }
            let sidecar = AssetSource.sidecarURL(for: url)
            if !FileManager.default.fileExists(atPath: sidecar.path) {
                try CutawayEdit.writeLocalSidecar(to: sidecar)
                created.append(sidecar)
            }
        } catch {
            for url in created { try? FileManager.default.removeItem(at: url) }
            if let e = error as? PipelineError { throw e }
            throw .user("cannot write the asset sidecar: \(error.localizedDescription)")
        }
        return placed.relative
    }

    static func parseCrop(_ text: String?) throws(PipelineError) -> NormalizedRect? {
        guard let text else { return nil }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
            .map { Double($0.trimmingCharacters(in: .whitespaces)) }
        let n = parts.compactMap { $0 }
        guard parts.count == 4, n.count == 4 else { throw .user("--crop needs x,y,width,height (0–1, top-left origin)") }
        let rect = NormalizedRect(x: n[0], y: n[1], width: n[2], height: n[3])
        let probe = RenderTimeline.Cutaway(id: "", kind: "", asset: "", outputStart: 0, outputEnd: 0, crop: rect)
        guard probe.validCrop != nil else {
            throw .user("--crop must lie inside 0–1 with sides ≥ \(RenderTimeline.Cutaway.minCropSide)")
        }
        return rect
    }

    /// `k=v` pairs; a value that parses as JSON (number, bool, array, object) is used as such, else it is a string.
    static func parseParams(_ items: [String]) throws(PipelineError) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for item in items {
            let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty else { throw .user("--param '\(item)' must look like key=value") }
            guard out[parts[0]] == nil else { throw .user("--param '\(parts[0])' is given twice") }
            out[parts[0]] = (try? JSONDecoder().decode(JSONValue.self, from: Data(parts[1].utf8))) ?? .string(parts[1])
        }
        return out
    }
}
