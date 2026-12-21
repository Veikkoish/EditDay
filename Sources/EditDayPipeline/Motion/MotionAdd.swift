import EditDayCore
import Foundation

/// `eday motion add`: validate, render, then one `mutate`. A failure leaves project.json untouched.
extension MotionPipeline {
    public struct AddRequest: Sendable {
        public var template: String?
        /// A bespoke page (any path); copied into `assets/motion/src/` when it is not already there.
        public var html: String?
        public var startWord: Int
        public var endWord: Int
        /// JSON object text for the template params.
        public var values: String?
        /// `name=WORD` items.
        public var cues: [String]
        public var backdrop: String?

        public init(template: String? = nil, html: String? = nil, startWord: Int, endWord: Int,
                    values: String? = nil, cues: [String] = [], backdrop: String? = nil) {
            self.template = template; self.html = html; self.startWord = startWord; self.endWord = endWord
            self.values = values; self.cues = cues; self.backdrop = backdrop
        }
    }

    public func add(_ request: AddRequest, paths: EditDayPaths, projectDir: URL,
                    progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> CutawayEditSummary {
        let words = try CutawayEdit.words(projectDir: projectDir).words
        guard words.indices.contains(request.startWord), words.indices.contains(request.endWord),
              request.startWord <= request.endWord else {
            throw .user("word range \(request.startWord)–\(request.endWord) is invalid (words 0–\(words.count - 1), start ≤ end)")
        }
        guard (request.template == nil) != (request.html == nil) else { throw .user("give exactly one of --template or --html") }
        var params: [String: JSONValue] = [:]
        if let text = request.values {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), value.objectValue != nil else {
                throw .user("values must be a JSON object")
            }
            params["values"] = value
        }
        var cues: [String: JSONValue] = [:]
        for item in request.cues {
            let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty, let word = Int(parts[1]) else {
                throw .user("cue '\(item)' must look like name=WORD")
            }
            guard words.indices.contains(word) else { throw .user("cue '\(item)': word \(word) is outside 0–\(words.count - 1)") }
            guard cues[parts[0]] == nil else { throw .user("cue '\(parts[0])' is given twice") }
            cues[parts[0]] = .object(["word": .int(Int64(word))])
        }
        if !cues.isEmpty { params["cues"] = .object(cues) }
        params["backdrop"] = .string(request.backdrop ?? "scrim")

        var copied: URL?
        if let template = request.template {
            params["template"] = .string(template)
        } else if let html = request.html {
            let placed = try placePage(html, paths: paths, projectDir: projectDir)
            params["html"] = .string(placed.relative)
            copied = placed.copied
        }

        do throws(PipelineError) {
            let inputs = try RenderInputs.load(projectDir: projectDir)
            var cutaway = Cutaway(id: "new", start: .word(request.startWord), end: .word(request.endWord),
                                  kind: .motion, params: .object(params))
            let piece = try MotionPieces.resolve(cutaway, inputs: inputs, projectDir: projectDir,
                                                 templates: templatesDirectory, backend: renderer.backend)
            let result = try await materialize(piece, id: "new", projectDir: projectDir, progress: progress)
            cutaway = Self.stamped(cutaway, piece: piece)
            let before = inputs
            var newID = ""
            let ready = cutaway
            let store = ProjectStore(directory: projectDir)
            let project = try wrapStore { () throws(StoreError) in
                try store.mutate(command: "motion add") { p in
                    newID = CutawayEdit.nextID(p.cutaways)
                    var c = ready
                    c.id = newID
                    p.cutaways.append(c)
                    return "added motion \(newID) (words \(request.startWord)–\(request.endWord))"
                }
            }
            let what = piece.spec.template ?? piece.spec.htmlPath ?? "motion"
            var lines = ["added \(newID): motion \(what) over words \(request.startWord)–\(request.endWord), \(Format.number(piece.spec.duration, 1)) s (v\(project.version))",
                         "\(result.status) \(result.frames) frames in \(Format.number(result.wallSeconds, 1)) s, \(Format.number(Double(result.bytes) / 1e6, 1)) MB, \(piece.asset)"]
            lines += piece.notes.map { "note: \($0.replacingOccurrences(of: "cutaway new:", with: "cutaway \(newID):"))" }
            lines += CutawayEdit.timelineNotes(added: newID, before: before, projectDir: projectDir)
            return CutawayEditSummary(id: newID, asset: piece.asset, copied: copied != nil, version: project.version, lines: lines)
        } catch {
            if let copied { try? FileManager.default.removeItem(at: copied) }
            throw error
        }
    }

    /// Project-relative path of the page under `assets/motion/src/`, copying it there if needed. Only the HTML file
    /// is copied: a bespoke page that needs sibling files must already live in that folder.
    func placePage(_ path: String, paths: EditDayPaths, projectDir: URL) throws(PipelineError) -> (relative: String, copied: URL?) {
        let file = try CutawayEdit(paths: paths).locate(path, projectDir: projectDir)
        guard file.pathExtension.lowercased() == "html" else { throw .user("--html needs an .html file") }
        try Self.prepareFolder(projectDir: projectDir, subfolder: MotionPieces.sourceFolder)
        let dir = projectDir.appendingPathComponent(MotionPieces.sourceFolder, isDirectory: true)
        let resolved = file.resolvingSymlinksInPath()
        let root = dir.resolvingSymlinksInPath().path + "/"
        if resolved.path.hasPrefix(root) {
            return (MotionPieces.sourceFolder + "/" + String(resolved.path.dropFirst(root.count)), nil)
        }
        let fm = FileManager.default
        let stem = file.deletingPathExtension().lastPathComponent
        var name = file.lastPathComponent, n = 2
        while fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
            if fm.contentsEqual(atPath: resolved.path, andPath: dir.appendingPathComponent(name).path) {
                return (MotionPieces.sourceFolder + "/" + name, nil)
            }
            name = "\(stem)-\(n).html"
            n += 1
        }
        let target = dir.appendingPathComponent(name)
        do { try fm.copyItem(at: resolved, to: target) } catch {
            throw .user("cannot copy \(file.path) into the project: \(error.localizedDescription)")
        }
        return (MotionPieces.sourceFolder + "/" + name, target)
    }
}
