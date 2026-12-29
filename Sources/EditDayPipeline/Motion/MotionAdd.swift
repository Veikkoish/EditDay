import EditDayCore
import Foundation

/// `eday motion add`: validate, render, then one `mutate`. A failure leaves project.json untouched.
extension MotionPipeline {
    public struct AddRequest: Sendable {
        public var template: String?
        /// A bespoke page (any path); copied into `assets/motion/src/` when it is not already there.
        public var html: String?
        /// Word range; or nil, with `at` + `duration` in timeline seconds.
        public var startWord: Int?
        public var endWord: Int?
        public var at: Double?
        public var duration: Double?
        /// 0 = G1, 1 = G2.
        public var lane: Int = 0
        /// Name on the timeline; nil = the page's or template's.
        public var name: String?
        /// JSON object text for the template params.
        public var values: String?
        /// `name=WORD` items.
        public var cues: [String]
        public var backdrop: String?

        public init(template: String? = nil, html: String? = nil, startWord: Int? = nil, endWord: Int? = nil,
                    at: Double? = nil, duration: Double? = nil, lane: Int = 0, name: String? = nil,
                    values: String? = nil, cues: [String] = [], backdrop: String? = nil) {
            self.template = template; self.html = html; self.startWord = startWord; self.endWord = endWord
            self.values = values; self.cues = cues; self.backdrop = backdrop
            self.at = at; self.duration = duration; self.lane = lane; self.name = name
        }
    }

    public func add(_ request: AddRequest, paths: EditDayPaths, projectDir: URL,
                    progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> CutawayEditSummary {
        guard (0...1).contains(request.lane) else { throw .user("motion graphics go on G1 or G2") }
        let timed = request.at != nil
        guard timed != (request.startWord != nil), timed == (request.duration != nil), timed == (request.endWord == nil) else {
            throw .user("give a word range (--start-word, --end-word) or a time (--at, --duration)")
        }
        let words = timed && request.cues.isEmpty ? [] : try CutawayEdit.words(projectDir: projectDir).words
        if let start = request.startWord, let end = request.endWord {
            guard words.indices.contains(start), words.indices.contains(end), start <= end else {
                throw .user("word range \(start)–\(end) is invalid (words 0–\(words.count - 1), start ≤ end)")
            }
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
            if let name = request.template, let templates = templatesDirectory,
               let schema = try MotionTemplates.schema(for: name, in: templates) {
                var problems = MotionSettings.unusable(params["values"] ?? .object([:]), schema: schema)
                if let known = MotionTemplateInfo(name: name, schema: schema).cues, let odd = cues.keys.sorted().first(where: { !known.contains($0) }) {
                    problems.append("\(name) has no cue '\(odd)'" + (known.isEmpty ? "" : " (cues: \(known.joined(separator: ", ")))"))
                }
                guard problems.isEmpty else { throw .user(problems.joined(separator: "; ")) }
            }
            let made = await TextCard.fitted(TextCard.fresh(.object(params), inputs: inputs), inputs: inputs, projectDir: projectDir)
            var cutaway = try Self.placed(request, params: made, inputs: inputs)
            let span = cutaway.manualRange.map { "\(Format.number($0.lowerBound, 2))–\(Format.number($0.upperBound, 2)) s" }
                ?? "words \(request.startWord ?? 0)–\(request.endWord ?? 0)"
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
                    return "added motion \(newID) (\(span))"
                }
            }
            let what = piece.spec.template ?? piece.spec.htmlPath ?? "motion"
            var lines = ["added \(newID): motion \(what) \"\(ready.title)\" on \(Cutaway.laneName(ready.lane)) over \(span), \(Format.number(piece.spec.duration, 1)) s (v\(project.version))",
                         "\(result.status) \(result.frames) frames in \(Format.number(result.wallSeconds, 1)) s, \(Format.number(Double(result.bytes) / 1e6, 1)) MB, \(piece.asset)"]
            lines += piece.notes.map { "note: \($0.replacingOccurrences(of: "cutaway new:", with: "cutaway \(newID):"))" }
            lines += CutawayEdit.timelineNotes(added: newID, before: before, projectDir: projectDir)
            return CutawayEditSummary(id: newID, asset: piece.asset, copied: copied != nil, version: project.version, lines: lines)
        } catch {
            if let copied { try? FileManager.default.removeItem(at: copied) }
            throw error
        }
    }

    private static func placed(_ request: AddRequest, params: JSONValue, inputs: RenderInputs) throws(PipelineError) -> Cutaway {
        var cutaway: Cutaway
        if let at = request.at, let duration = request.duration {
            let total = inputs.timeline.duration
            guard at.isFinite, duration.isFinite, at >= 0, duration > 0, at < total else {
                throw .user("--at must be on the timeline (0–\(Format.number(total, 2)) s) and --duration above 0")
            }
            let range = at...min(total, at + duration), map = inputs.detailed.map
            // Placed by its output range; the source anchors are only a fallback (see `addTextCard`).
            let first = map.sourceTime(forOutput: range.lowerBound + 0.001)?.time ?? 0
            let last = map.sourceTime(forOutput: range.upperBound - 0.001)?.time ?? first
            cutaway = Cutaway(id: "new", start: .t(first), end: .t(max(first, last)), kind: .motion, params: params)
            cutaway.manualRange = range
        } else {
            cutaway = Cutaway(id: "new", start: .word(request.startWord ?? 0), end: .word(request.endWord ?? 0), kind: .motion, params: params)
        }
        cutaway.lane = request.lane
        cutaway.name = request.name.flatMap(Cutaway.cleanName)
        return cutaway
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
