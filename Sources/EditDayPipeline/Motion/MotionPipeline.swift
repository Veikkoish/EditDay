import EditDayCore
import EditDayGraphics
import Foundation

/// One piece in `eday motion render` output.
public struct MotionPieceResult: Codable, Sendable, Equatable {
    public var id: String
    public var asset: String
    public var hash: String
    /// "rendered" or "cached".
    public var status: String
    public var frames: Int
    /// Wall time of the render that produced the file (a cached piece reports the recorded one).
    public var wallSeconds: Double
    public var bytes: Int

    public var humanLine: String {
        "\(id)  \(status)  \(frames) frames  \(Format.number(wallSeconds, 1)) s  \(Format.number(Double(bytes) / 1e6, 1)) MB  \(asset)"
    }
}

/// Provenance sidecar of a rendered piece. Decodes as an `AssetSource`; the render numbers ride along.
struct MotionSidecar: Codable {
    var service: String
    var license: String
    var attribution: String
    var fetched: Date
    var frames: Int
    var wallSeconds: Double
    var bytes: Int
}

/// What `MotionPipeline.ensure` did: notes to print and the ids of pieces that failed to render.
public struct MotionEnsureOutcome: Sendable, Equatable {
    public var notes: [String]
    public var failed: [String]
}

/// Renders, caches and records the motion cutaways of a project.
public struct MotionPipeline: Sendable {
    let renderer: any MotionRendering
    let templatesDirectory: URL?

    public init() {
        self.init(renderer: MotionRenderers.default(), templatesDirectory: MotionRenderers.templatesDirectory)
    }

    init(renderer: any MotionRendering, templatesDirectory: URL?) {
        self.renderer = renderer
        self.templatesDirectory = templatesDirectory
    }

    public func templates() -> [MotionTemplateInfo] { MotionTemplates.list(in: templatesDirectory) }

    /// Renders every motion cutaway whose hash changed or whose file is missing, and records `asset` +
    /// `params.hash` in one history version. Returns notes (skipped pieces, dropped cues).
    public func ensureRendered(projectDir: URL) async throws(PipelineError) -> [String] {
        try await ensure(projectDir: projectDir).notes
    }

    /// Like `ensureRendered`, for `eday render`: a piece whose render fails becomes a note and its id is returned in
    /// `failed` (the caller excludes it rather than drawing a stale file). The pieces that did render are still
    /// recorded. Hidden graphics are left alone: nobody sees them. `MotionError.cancelled` still aborts.
    public func ensure(projectDir: URL, progress: (@Sendable (String, Double) -> Void)? = nil) async throws(PipelineError) -> MotionEnsureOutcome {
        Self.sweepPartials(projectDir: projectDir)
        let out = try await render(projectDir: projectDir, id: nil, force: false, tolerateFailures: true, hidden: false, progress: progress)
        return MotionEnsureOutcome(notes: out.notes, failed: out.failed)
    }

    /// `id` nil = all motion cutaways. A piece that cannot be resolved is an error when named, a note otherwise.
    public func render(projectDir: URL, id: String? = nil, force: Bool = false,
                       progress: (@Sendable (String, Double) -> Void)? = nil)
        async throws(PipelineError) -> (pieces: [MotionPieceResult], notes: [String]) {
        let out = try await render(projectDir: projectDir, id: id, force: force, tolerateFailures: false, progress: progress)
        return (out.pieces, out.notes)
    }

    func render(projectDir: URL, id: String?, force: Bool, tolerateFailures: Bool, hidden: Bool = true,
                progress: (@Sendable (String, Double) -> Void)?)
        async throws(PipelineError) -> (pieces: [MotionPieceResult], notes: [String], failed: [String]) {
        let inputs = try RenderInputs.load(projectDir: projectDir)
        let rows = EditorTrackState.load(directory: projectDir).hidden
        let all = inputs.project.cutaways.filter { $0.kind == .motion && (hidden || !($0.hidden == true || rows.contains($0.lane))) }
        let targets = id.map { wanted in all.filter { $0.id == wanted } } ?? all
        if let id, targets.isEmpty {
            throw .user("no motion cutaway '\(id)'" + (all.isEmpty ? " (the project has none)" : " (ids: \(all.map(\.id).prefix(20).joined(separator: ", ")))"))
        }
        var results: [MotionPieceResult] = [], notes: [String] = []
        var updates: [(rendered: Cutaway, piece: MotionPiece)] = []
        var failed: [String] = []
        for cutaway in targets {
            let piece: MotionPiece
            do {
                piece = try MotionPieces.resolve(cutaway, inputs: inputs, projectDir: projectDir,
                                                 templates: templatesDirectory, backend: renderer.backend)
            } catch {
                if id != nil { throw .user("cutaway \(cutaway.id): \(error.message)") }
                notes.append("motion \(cutaway.id) not rendered: \(error.message)")
                failed.append(cutaway.id)
                continue
            }
            notes += piece.notes
            let label = cutaway.id
            let result: MotionPieceResult
            do throws(PipelineError) {
                result = try await materialize(piece, id: label, projectDir: projectDir, force: force,
                                               progress: progress.map { p in { @Sendable fraction in p(label, fraction) } })
            } catch {
                if !tolerateFailures || error == .motion(.cancelled) || Task.isCancelled { throw error }
                notes.append("motion \(cutaway.id) failed, left out of this render: \(error.message)")
                failed.append(cutaway.id)
                continue
            }
            results.append(result)
            if cutaway.asset != piece.asset || cutaway.params?["hash"]?.stringValue != piece.hash {
                updates.append((cutaway, piece))
            }
        }
        if !updates.isEmpty { notes += try record(updates, projectDir: projectDir) }
        return (results, notes, failed)
    }

    /// Renders motion cutaway `id` into the cache (`assets/motion/<hash>.mov` + sidecar) for its current hash, and
    /// does **not** touch `project.json` (D6): the preview picks the file up by hash (`RenderInputs`), and the next
    /// `eday render` records `asset` + `hash`. A cached file is only touched (gc grace period). Cancellable.
    public func prepare(projectDir: URL, id: String, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> MotionPieceResult {
        let inputs = try RenderInputs.load(projectDir: projectDir, motionTemplates: templatesDirectory)
        guard let cutaway = inputs.project.cutaways.first(where: { $0.id == id }) else {
            throw .user("no cutaway '\(id)'")
        }
        guard cutaway.kind == .motion else { throw .user("cutaway \(id) is not a motion piece") }
        let piece: MotionPiece
        do {
            piece = try MotionPieces.resolve(cutaway, inputs: inputs, projectDir: projectDir,
                                             templates: templatesDirectory, backend: renderer.backend)
        } catch {
            throw .user("cutaway \(id): \(error.message)")
        }
        if Task.isCancelled { throw .motion(.cancelled) }
        return try await materialize(piece, id: id, projectDir: projectDir, progress: progress)
    }

    /// The cached file for `piece`, rendering it when it is missing (or `force`).
    func materialize(_ piece: MotionPiece, id: String, projectDir: URL, force: Bool = false,
                     progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> MotionPieceResult {
        let url = projectDir.appendingPathComponent(piece.asset)
        try Self.prepareFolder(projectDir: projectDir)
        let fm = FileManager.default
        let sidecarURL = AssetSource.sidecarURL(for: url)
        if !force, fm.fileExists(atPath: url.path) {
            let saved = Self.readSidecar(sidecarURL)
            let bytes = ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
            // Touched, so gc's grace period covers the time until project.json references it again.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return MotionPieceResult(id: id, asset: piece.asset, hash: piece.hash, status: "cached",
                                     frames: saved?.frames ?? piece.spec.frameCount, wallSeconds: saved?.wallSeconds ?? 0, bytes: bytes)
        }
        let report: MotionRenderReport
        do throws(MotionError) {
            report = try await renderer.render(piece.renderSpec, to: url, progress: progress)
        } catch {
            throw .motion(error)
        }
        let sidecar = MotionSidecar(service: "motion", license: "own",
                                    attribution: piece.spec.template ?? piece.spec.htmlPath ?? "bespoke",
                                    fetched: Date(), frames: report.frames, wallSeconds: report.wallSeconds, bytes: report.bytes)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        do { try encoder.encode(sidecar).write(to: sidecarURL, options: .atomic) } catch {
            throw .user("cannot write \(sidecarURL.lastPathComponent): \(error.localizedDescription)")
        }
        return MotionPieceResult(id: id, asset: piece.asset, hash: piece.hash, status: "rendered",
                                 frames: report.frames, wallSeconds: report.wallSeconds, bytes: report.bytes)
    }

    /// Writes `asset`, `params.hash` and `params.duration`, skipping cutaways that changed while we rendered.
    func record(_ updates: [(rendered: Cutaway, piece: MotionPiece)], projectDir: URL) throws(PipelineError) -> [String] {
        var notes: [String] = []
        let store = ProjectStore(directory: projectDir)
        _ = try wrapStore { () throws(StoreError) in
            try store.mutate(command: "motion render") { p in
                notes = []
                var ids: [String] = []
                for (rendered, piece) in updates {
                    guard let i = p.cutaways.firstIndex(where: { $0.id == rendered.id }),
                          Self.decisions(p.cutaways[i]) == Self.decisions(rendered) else {
                        notes.append("motion \(rendered.id) changed while rendering; run eday motion render again")
                        continue
                    }
                    p.cutaways[i] = Self.stamped(p.cutaways[i], piece: piece)
                    ids.append(rendered.id)
                }
                return ids.isEmpty ? "motion render: nothing to record" : "rendered motion \(ids.joined(separator: ", "))"
            }
        }
        return notes
    }

    /// The cutaway without its derived fields, for "did anyone edit this meanwhile".
    static func decisions(_ c: Cutaway) -> Cutaway {
        var out = c
        out.asset = nil
        if var params = c.params?.objectValue {
            params["hash"] = nil; params["duration"] = nil
            out.params = .object(params)
        }
        return out
    }

    static func stamped(_ c: Cutaway, piece: MotionPiece) -> Cutaway {
        var out = c
        var params = c.params?.objectValue ?? [:]
        params["hash"] = .string(piece.hash)
        params["duration"] = .number((piece.spec.duration * 1000).rounded() / 1000)
        out.asset = piece.asset
        out.params = .object(params)
        return out
    }

    static func readSidecar(_ url: URL) -> MotionSidecar? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(MotionSidecar.self, from: $0) }
    }

    /// Deletes `.<name>.partial-*.mov` leftovers of crashed renders in `assets/motion/` older than an hour.
    static func sweepPartials(projectDir: URL, now: Date = Date()) {
        let dir = projectDir.appendingPathComponent(MotionPieces.folder, isDirectory: true)
        let fm = FileManager.default
        guard !RenderInputs.isOutside(asset: MotionPieces.folder, projectDir: projectDir),
              let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix(".") && name.contains(".partial-") && name.hasSuffix(".mov") {
            let url = dir.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let modified = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > 3600 else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// Creates `assets/motion/` and refuses one that resolves outside the project.
    static func prepareFolder(projectDir: URL, subfolder: String = MotionPieces.folder) throws(PipelineError) {
        let dir = projectDir.appendingPathComponent(subfolder, isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            throw .user("cannot create \(subfolder): \(error.localizedDescription)")
        }
        let root = projectDir.standardizedFileURL.resolvingSymlinksInPath().path
        guard dir.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root + "/") else {
            throw .user("\(subfolder) points outside the project")
        }
    }
}
