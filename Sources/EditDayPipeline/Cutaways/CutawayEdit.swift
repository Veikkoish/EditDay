import EditDayCore
import EditDayMedia
import Foundation
import UniformTypeIdentifiers

public struct CutawayEditSummary: Codable, Sendable, Equatable {
    public var id: String
    public var asset: String?
    public var copied: Bool
    public var version: Int
    public var lines: [String]
}

/// `eday cutaway add | remove`: validated edits of `project.cutaways`, each one history version.
public struct CutawayEdit: Sendable {
    public struct AddRequest: Sendable {
        public var startWord: Int
        public var endWord: Int
        /// Project-relative, absolute or cwd-relative path.
        public var asset: String
        /// `photo` or `video`; inferred from the file extension when nil.
        public var kind: String?
        public var motion: String?
        public var assetIn: Double?

        public init(startWord: Int, endWord: Int, asset: String, kind: String? = nil, motion: String? = nil, assetIn: Double? = nil) {
            self.startWord = startWord; self.endWord = endWord; self.asset = asset
            self.kind = kind; self.motion = motion; self.assetIn = assetIn
        }
    }

    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    public func add(_ request: AddRequest, projectDir: URL) throws(PipelineError) -> CutawayEditSummary {
        let words = try Self.words(projectDir: projectDir)
        guard words.words.indices.contains(request.startWord), words.words.indices.contains(request.endWord),
              request.startWord <= request.endWord
        else {
            throw .user("word range \(request.startWord)–\(request.endWord) is invalid (words 0–\(words.words.count - 1), start ≤ end)")
        }
        let file = try locate(request.asset, projectDir: projectDir)
        let kind = try Self.kind(of: file, explicit: request.kind)
        try Self.checkOpens(file, kind: kind)
        if let motion = request.motion {
            guard motion == "slow-push" else { throw .user("unknown motion '\(motion)' (use slow-push)") }
            guard kind == "photo" else { throw .user("--motion applies to photo cutaways only") }
        }
        if let t = request.assetIn {
            guard kind == "video" else { throw .user("--in applies to video cutaways only") }
            guard t.isFinite, t >= 0 else { throw .user("--in must be a number of seconds ≥ 0") }
        }

        let before = try? RenderInputs.load(projectDir: projectDir)
        let (relative, copied) = try place(file, kind: kind, projectDir: projectDir)
        let asset = projectDir.appendingPathComponent(relative)
        var created = copied ? [asset] : []
        var newID = ""
        var summary: CutawayEditSummary
        do {
            let sidecar = AssetSource.sidecarURL(for: asset)
            if !FileManager.default.fileExists(atPath: sidecar.path) {
                try Self.writeLocalSidecar(to: sidecar)
                created.append(sidecar)
            }
            let store = ProjectStore(directory: projectDir)
            let project = try store.mutate(command: "cutaway add") { p in
                newID = Self.nextID(p.cutaways)
                p.cutaways.append(Cutaway(
                    id: newID, start: .word(request.startWord), end: .word(request.endWord),
                    kind: CutawayKind(rawValue: kind), asset: relative, motion: request.motion,
                    params: request.assetIn.map { .object(["in": .number($0)]) }))
                return "added cutaway \(newID) (\(kind), words \(request.startWord)–\(request.endWord))"
            }
            var lines = ["added \(newID): \(kind) over words \(request.startWord)–\(request.endWord), \(relative) (v\(project.version))"]
            if copied {
                lines.append("copied into the project from \(file.path)")
            } else if request.asset != relative {
                lines.append("using \(relative), already in the project")
            }
            summary = CutawayEditSummary(id: newID, asset: relative, copied: copied, version: project.version, lines: lines)
        } catch {
            for url in created { try? FileManager.default.removeItem(at: url) }
            if let e = error as? StoreError { throw .store(e) }
            throw .user("cannot add cutaway: \(error.localizedDescription)")
        }
        // Outside the do/catch: the cutaway is committed, so nothing here may delete its asset.
        summary.lines += Self.timelineNotes(added: newID, before: before, projectDir: projectDir)
        return summary
    }

    /// Cutaways that the addition caused to be dropped or cut short, one line each.
    static func timelineNotes(added id: String, before: RenderInputs?, projectDir: URL) -> [String] {
        guard let after = try? RenderInputs.load(projectDir: projectDir) else {
            return ["note: could not rebuild the timeline to check the cutaway"]
        }
        let known = Set(before?.detailed.droppedCutaways.map(\.id) ?? [])
        var notes = after.detailed.droppedCutaways.filter { !known.contains($0.id) }.map { "note: \($0.note)" }
        var solo = after.project
        solo.cutaways.removeAll { $0.id != id }
        let alone = TimelineBuilder.buildDetailed(project: solo, words: after.words, captions: nil, style: after.style)
        let previous = (before?.timeline.cutaways ?? []) + alone.timeline.cutaways
        for c in after.timeline.cutaways {
            guard let was = previous.first(where: { $0.id == c.id }), c.outputEnd < was.outputEnd - 1e-6 else { continue }
            notes.append("note: cutaway \(c.id): truncated to \(Format.number(c.duration, 1)) s by the next cutaway")
        }
        return notes
    }

    /// Brings a photo or video into the project (files outside are copied to `assets/<kind>/`), with a `local`
    /// sidecar if it has none. Does not touch `project.json`.
    public func importAsset(_ file: URL, kind: String?, projectDir: URL) throws(PipelineError) -> (relative: String, kind: String) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir), !isDir.boolValue else {
            throw .user("asset not found: \(file.path)")
        }
        let kind = try Self.kind(of: file, explicit: kind)
        try Self.checkOpens(file, kind: kind)
        let (relative, _) = try place(file, kind: kind, projectDir: projectDir)
        let sidecar = AssetSource.sidecarURL(for: projectDir.appendingPathComponent(relative))
        if !FileManager.default.fileExists(atPath: sidecar.path) {
            do { try Self.writeLocalSidecar(to: sidecar) } catch {
                throw .user("cannot write \(sidecar.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (relative, kind)
    }

    /// Removes the cutaway; its asset file stays in the project (undo needs it).
    public func remove(id: String, projectDir: URL) throws(PipelineError) -> CutawayEditSummary {
        let store = ProjectStore(directory: projectDir)
        let current = try wrapStore { () throws(StoreError) in try store.load() }
        guard let found = current.cutaways.first(where: { $0.id == id }) else {
            let ids = current.cutaways.map(\.id).prefix(20).joined(separator: ", ")
            throw .user("no cutaway '\(id)'" + (ids.isEmpty ? " (the project has none)" : " (ids: \(ids))"))
        }
        let project = try wrapStore { () throws(StoreError) in
            try store.mutate(command: "cutaway remove") { p in
                p.cutaways.removeAll { $0.id == id }
                return "removed cutaway \(id)"
            }
        }
        return CutawayEditSummary(id: id, asset: found.asset, copied: false, version: project.version,
                                  lines: ["removed \(id) (v\(project.version)); the asset file was kept"])
    }

    // MARK: - Helpers

    static func words(projectDir: URL) throws(PipelineError) -> WordTranscript {
        let url = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        guard FileManager.default.fileExists(atPath: url.path) else { throw .user("no transcript; run eday transcribe") }
        return try TranscriptFiles.read(WordTranscript.self, url)
    }

    static func nextID(_ cutaways: [Cutaway]) -> String {
        let used = Set(cutaways.map(\.id))
        var n = 1
        while used.contains("c\(n)") { n += 1 }
        return "c\(n)"
    }

    /// A relative path is looked up in the project first, then in the current directory.
    public func locate(_ path: String, projectDir: URL) throws(PipelineError) -> URL {
        var candidates = [paths.expand(path)]
        if !path.hasPrefix("/"), !path.hasPrefix("~") {
            candidates.insert(projectDir.appendingPathComponent(path).standardizedFileURL, at: 0)
        }
        for url in candidates {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue { return url }
        }
        throw .user("asset not found: \(path)")
    }

    static func kind(of file: URL, explicit: String?) throws(PipelineError) -> String {
        guard explicit != "motion" else { throw .user("motion graphics are added with eday motion add") }
        let type = UTType(filenameExtension: file.pathExtension)
        let inferred: String? = type.flatMap {
            if $0.conforms(to: .image), !$0.conforms(to: .svg) { return "photo" }
            if $0.conforms(to: .movie) || $0.conforms(to: .video) { return "video" }
            return nil
        }
        guard let inferred else { throw .user("\(file.lastPathComponent) is not an image or video file") }
        if let explicit {
            guard explicit == "photo" || explicit == "video" else { throw .user("--kind must be photo or video") }
            guard explicit == inferred else { throw .user("\(file.lastPathComponent) looks like a \(inferred), not a \(explicit)") }
        }
        return inferred
    }

    /// Refuses a file that would only be left out of the video later. Blocking.
    static func checkOpens(_ file: URL, kind: String) throws(PipelineError) {
        guard !(kind == "photo" ? MediaCheck.opensAsPhoto(file) : MediaCheck.opensAsVideo(file)) else { return }
        let why = MediaProbe.foreignFormat(file).map { ": " + $0 } ?? ""
        throw .user("\(file.lastPathComponent) cannot be opened as a \(kind)\(why)")
    }

    /// Project-relative path of `file`; files outside the project are copied to `assets/<kind>/` under a free name.
    func place(_ file: URL, kind: String, projectDir: URL) throws(PipelineError) -> (relative: String, copied: Bool) {
        let root = projectDir.resolvingSymlinksInPath().path
        let parent = file.deletingLastPathComponent().resolvingSymlinksInPath().path
        // A link inside the project whose target is outside is copied like any outside file.
        let targetInside = file.resolvingSymlinksInPath().path.hasPrefix(root + "/")
        if targetInside, parent == root { return (file.lastPathComponent, false) }
        if targetInside, parent.hasPrefix(root + "/") {
            return (String(parent.dropFirst(root.count + 1)) + "/" + file.lastPathComponent, false)
        }
        let fm = FileManager.default
        let dir = projectDir.appendingPathComponent("assets/\(kind)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard dir.resolvingSymlinksInPath().path.hasPrefix(root + "/") else {
                throw PipelineError.user("assets folder points outside the project")
            }
            let stem = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension
            var name = file.lastPathComponent
            var n = 2
            while fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
                // The same file added again (several cutaways from one recording) is not duplicated.
                if fm.contentsEqual(atPath: file.resolvingSymlinksInPath().path, andPath: dir.appendingPathComponent(name).path) {
                    return ("assets/\(kind)/\(name)", false)
                }
                name = "\(stem)-\(n).\(ext)"
                n += 1
            }
            // Copy the link target, not the link, so the project keeps working if the link goes away.
            try fm.copyItem(at: file.resolvingSymlinksInPath(), to: dir.appendingPathComponent(name))
            return ("assets/\(kind)/\(name)", true)
        } catch let error as PipelineError {
            throw error
        } catch {
            throw .user("cannot copy \(file.path) into the project: \(error.localizedDescription)")
        }
    }

    static func writeLocalSidecar(to url: URL, now: Date = Date()) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(AssetSource(service: "local", fetched: now)).write(to: url, options: .atomic)
    }
}
