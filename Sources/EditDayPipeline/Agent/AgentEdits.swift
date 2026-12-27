import EditDayCore
import Foundation

public struct AgentEditResult: Codable, Sendable, Equatable {
    public var version: Int
    /// The clip or track that was added or changed.
    public var id: String?
    public var lines: [String]
}

/// Edits an agent makes through `eday`. Each is one undo step on the state read when the command starts; with
/// `atVersion` (from `eday here`) it is refused if the project has moved on since the agent looked.
public struct AgentEdits: Sendable {
    public let projectDir: URL
    public var atVersion: Int?
    var motion = MotionPipeline()
    var follower = MarkFollower()

    public init(projectDir: URL, atVersion: Int? = nil) {
        self.projectDir = projectDir
        self.atVersion = atVersion
    }

    public struct Opened: Sendable {
        public let session: ProjectSession
        public let project: Project
        public let content: SessionContent
        public let base: EditBase
    }

    public func open() async throws(PipelineError) -> Opened {
        let session = try await ProjectSession.open(projectDir, watch: false)
        let state = await session.state()
        if let atVersion, state.base.version != atVersion {
            throw .user("the project is at v\(state.base.version), not v\(atVersion); look again with eday here or eday timeline")
        }
        return Opened(session: session, project: state.content.inputs.project, content: state.content, base: state.base)
    }

    /// Runs `body` as one strict edit. It returns the saved snapshot, the id it touched and what to say.
    public func perform(_ body: (Opened) async throws(PipelineError) -> (ProjectSnapshot, id: String?, line: String))
        async throws(PipelineError) -> AgentEditResult {
        let (saved, id, line) = try await body(open())
        return AgentEditResult(version: saved.version, id: id, lines: ["\(line) (v\(saved.version))"])
    }

    // MARK: - Set

    /// Applies all `fields` to overlay `id` as one version. A motion graphic is rendered first, so the edit and its
    /// new picture land together.
    public func set(_ id: String, _ fields: [AgentField]) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open(), dir = projectDir
        if id.hasPrefix("V1:") { return try await setClip(id, fields, opened) }
        let index = try ProjectSession.cutawayIndex(id, in: opened.project)
        let original = opened.project.cutaways[index]
        var project = opened.project
        try AgentField.apply(fields, to: id, project: &project, content: opened.content, projectDir: dir)
        let changed = project.cutaways[index]
        guard changed != original else {
            return AgentEditResult(version: opened.base.version, id: id, lines: ["\(id) already has those values; nothing changed"])
        }
        var piece: MotionPiece?, note: [String] = []
        // Nobody sees a graphic that is only being hidden, so it need not be drawn.
        if changed.kind == .motion, !(changed.hidden == true && fields.map(\.key) == ["hidden"]) {
            var inputs = opened.content.inputs
            inputs.project = project
            let resolved = try MotionPieces.resolve(changed, inputs: inputs, projectDir: dir,
                                                    templates: motion.templatesDirectory, backend: motion.renderer.backend)
            let rendered = try await motion.materialize(resolved, id: id, projectDir: dir)
            piece = resolved
            note = resolved.notes + ["\(rendered.status) \(rendered.frames) frames"]
        }
        let ready = piece
        // Rendering takes a while; edits to other clips meanwhile are fine, edits to this one are not.
        let saved = try await opened.session.edit(command: "set", expected: piece == nil ? opened.base : nil) { project, content throws(PipelineError) in
            let i = try ProjectSession.cutawayIndex(id, in: project)
            guard project.cutaways[i] == original else { throw ProjectSession.staleEdit }
            try AgentField.apply(fields, to: id, project: &project, content: content, projectDir: dir)
            if let ready { project.cutaways[i] = MotionPipeline.stamped(project.cutaways[i], piece: ready) }
            return "\(project.cutaways[i].title): " + fields.map { "\($0.key)=\($0.value.prefix(40))" }.joined(separator: ", ")
        }
        let what = fields.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        return AgentEditResult(version: saved.version, id: id, lines: ["set \(id) \(what) (v\(saved.version))"] + note)
    }

    /// A V1 clip takes `hidden`, or the fields of its marks.
    private func setClip(_ id: String, _ fields: [AgentField], _ opened: Opened) async throws(PipelineError) -> AgentEditResult {
        if let hidden = fields.first(where: { $0.key == "hidden" }) {
            guard fields.count == 1 else { throw .user("change hidden and the marks of a V1 clip in separate commands") }
            let off = try hidden.hides(), item = ItemVisibility.Item.picture(String(id.dropFirst(3)))
            guard let isOff = ItemVisibility.isOff(item, in: opened.project) else { throw .user("No clip \(id) on V1 (see eday timeline)") }
            guard off != isOff else {
                return AgentEditResult(version: opened.base.version, id: id, lines: ["\(id) already has those values; nothing changed"])
            }
            let saved = try await opened.session.setOff([item], off: off, name: id, expected: opened.base)
            return AgentEditResult(version: saved.version, id: id, lines: ["set \(id) hidden=\(hidden.value) (v\(saved.version))"])
        }
        let clip = try MarkClip.find(id, in: opened.content), before = clip.marks(in: opened.project)
        let marks = try AgentField.marks(fields, on: clip, before)
        guard marks != before else {
            return AgentEditResult(version: opened.base.version, id: id, lines: ["\(id) already has those values; nothing changed"])
        }
        let what = fields.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let saved = try await opened.session.setHighlights(id: id, highlights: marks, expected: opened.base)
        return AgentEditResult(version: saved.version, id: id, lines: ["set \(id) \(what) (v\(saved.version))"])
    }

    // MARK: - Adding

    public func addCutaway(file: URL, at time: Double, lane: Int, mediaIn: Double, duration: Double?,
                           name: String?) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let known = Set(o.project.cutaways.map(\.id))
            let saved = try await o.session.addCutaway(file: file, at: time, lane: lane, mediaIn: mediaIn, duration: duration,
                                                       name: name, expected: o.base)
            let id = saved.project.cutaways.first { !known.contains($0.id) }?.id
            return (saved, id, "added \(id ?? "clip") on \(Cutaway.laneName(lane)) at \(Self.start(of: id, in: saved, asked: time)) s")
        }
    }

    /// Where a new clip really starts: near the end of the video it moves back so that it fits.
    private static func start(of id: String?, in saved: ProjectSnapshot, asked: Double) -> String {
        Format.number(saved.project.cutaways.first { $0.id == id }?.manualRange?.lowerBound ?? asked, 2)
    }

    public func addText(_ text: String, preset name: String, at time: Double) async throws(PipelineError) -> AgentEditResult {
        guard let preset = TextCardPreset.all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw .user("unknown preset '\(name)' (presets: \(TextCardPreset.all.map(\.name).joined(separator: ", ")))")
        }
        var result = try await perform { o throws(PipelineError) in
            let made = try await o.session.addTextCard(preset, text: text, at: time, expected: o.base)
            return (made.snapshot, made.id, "added text \(made.id) at \(Self.start(of: made.id, in: made.snapshot, asked: time)) s")
        }
        if let id = result.id {
            do throws(PipelineError) { _ = try await motion.prepare(projectDir: projectDir, id: id) } catch {
                result.lines.append("note: added, but not rendered yet: \(error.message)")
            }
        }
        return result
    }

    // MARK: - Words

    public func words(_ range: ClosedRange<Int>, keep: Bool) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let digest = o.content.wordsDigest
            let saved = keep ? try await o.session.restoreWords(range, wordsDigest: digest, expected: o.base)
                             : try await o.session.removeWords(range, wordsDigest: digest, expected: o.base)
            return (saved, nil, "\(keep ? "restored" : "cut") words \(range.lowerBound)–\(range.upperBound)")
        }
    }

    public func undo() async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        let saved = try HistoryService(projectDir: projectDir).undo(expectedVersion: opened.base.version, expectedDigest: opened.base.digest)
        return AgentEditResult(version: saved.version, id: nil, lines: ["undid v\(opened.base.version) (now v\(saved.version))"])
    }
}
