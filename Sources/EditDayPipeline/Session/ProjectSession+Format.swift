import EditDayCore
import Foundation

extension ProjectSession {
    /// Gives the video another shape, rate or both as one version. The graphics in the result's `redrawn` and `fitted` are to be rendered again
    /// afterwards (`MotionPipeline.prepare`).
    @discardableResult
    public func setFormat(_ format: FormatEdit, expected: EditBase) async throws(PipelineError) -> (snapshot: ProjectSnapshot, change: ShapeChange) {
        guard let dir = content.inputs.projectDir else { throw .user("no project folder") }
        // Worked out on the state that is edited: `expected` is checked against it.
        let change = Self.changing(content, format).change
        let platforms = try Self.platforms()
        let saved = try await edit(command: "format", expected: expected) { project, _ throws(PipelineError) in
            let wanted = format.applied(to: project.format)
            guard project.format != wanted else { throw .user("The video is \(AgentEdits.line(wanted)) already.") }
            project.change(format, platforms: platforms) { MotionPieces.adapts($0, projectDir: dir) }
            return "format \(AgentEdits.line(wanted))"
        }
        return (saved, change)
    }

    /// What `setFormat` would do, without doing it.
    public static func changing(_ content: SessionContent, _ edit: FormatEdit) -> (project: Project, change: ShapeChange) {
        var project = content.inputs.project
        let change = project.change(edit, platforms: (try? platforms()) ?? []) { item in
            content.inputs.projectDir.map { MotionPieces.adapts(item, projectDir: $0) } ?? true
        }
        return (project, change)
    }

    static func platforms() throws(PipelineError) -> [Platform] {
        do { return try PlatformLoader.loadAll() } catch { throw .user("cannot load platform safe zones: \(error)") }
    }
}

extension ShapeChange {
    /// In whole sentences, for the app and `eday format`.
    public func lines(for edit: FormatEdit, footage: FrameRate?) -> [String] {
        func some(_ ids: [String], _ noun: String, _ one: String, _ many: String) -> String? {
            ids.isEmpty ? nil : "\(counted(ids.count, noun)) \(ids.count == 1 ? one : many)."
        }
        let turn = edit.shape == .wide ? "side by side" : "one above the other"
        var out: [String?] = []
        if let rate {
            out.append("Nothing moves in time. Edits from now on land on the frames of the new rate.")
            if let footage, footage != rate {
                out.append("The footage is \(footage.title) fps, so " + (rate.rawValue > footage.rawValue ? "movement gets no smoother." : "some of its frames are left out."))
            }
        }
        if edit.shape != nil { out.append("Clips fill the new shape. Faces that are followed are framed again.") }
        out += [
            some(redrawn, "graphic", "is drawn again", "are drawn again"),
            some(fitted, "custom page", "keeps its shape and is fitted into the picture", "keep their shape and are fitted into the picture"),
            some(cropped, "crop", "gets the new shape around the same middle", "get the new shape around the same middle"),
            some(turned, "split screen", "goes \(turn)", "go \(turn)"),
            some(shots, "Blender shot", "is cut off at the edges until it is rendered again", "are cut off at the edges until they are rendered again"),
            movesCaptions ? "Captions keep their size and move into the free part of the picture." : nil,
            edit.shape == nil || edit.shape == .vertical ? nil : "Phone previews and their safe zones are for 9:16 only.",
        ]
        return out.compactMap { $0 }
    }
}

extension AgentEdits {
    /// The shape and rate of the video, one line.
    public func format() async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        return AgentEditResult(version: opened.base.version, id: nil, lines: Self.lines(opened.project))
    }

    /// Another shape, rate or both, as one version, with its graphics drawn again. `dryRun` only says what would change.
    public func format(_ edit: FormatEdit, dryRun: Bool = false,
                       progress: (@Sendable (String, Double) -> Void)? = nil) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        guard edit.applied(to: opened.project.format) != opened.project.format else {
            return AgentEditResult(version: opened.base.version, id: nil, lines: ["\(Self.line(opened.project.format)) already; nothing changed"])
        }
        if dryRun {
            let (project, change) = ProjectSession.changing(opened.content, edit)
            return AgentEditResult(version: opened.base.version, id: nil, lines: ["would become \(Self.line(project.format))"] + change.lines(for: edit, footage: opened.project.footageRate))
        }
        let (saved, change) = try await opened.session.setFormat(edit, expected: opened.base)
        var lines = [Self.line(saved.project.format) + " (v\(saved.version))"] + change.lines(for: edit, footage: opened.project.footageRate)
        lines += try await redraw(change.redrawn + change.fitted, progress: progress)
        // A speaker who shares the picture is followed in every shape.
        do throws(PipelineError) {
            lines += try await FaceCache.ensure(try await open().content.inputs, progress: progress.map { p in { @Sendable in p("Finding faces", $0) } }).map { "note: " + $0 }
        } catch { lines.append("note: \(error.message); the middle of the picture shows") }
        return AgentEditResult(version: saved.version, id: nil, lines: lines)
    }

    /// Draws graphics into the cache, without a version of their own.
    private func redraw(_ ids: [String], progress: (@Sendable (String, Double) -> Void)?) async throws(PipelineError) -> [String] {
        var notes: [String] = []
        for (n, id) in ids.enumerated() {
            do throws(PipelineError) {
                _ = try await motion.prepare(projectDir: projectDir, id: id) { progress?("Drawing graphics", (Double(n) + $0) / Double(ids.count)) }
            } catch {
                if error == .motion(.cancelled) || Task.isCancelled { throw error }
                notes.append("note: \(id) is not drawn yet: \(error.message)")
            }
        }
        return notes
    }

    static func lines(_ project: Project) -> [String] {
        [line(project.format)] + (offer(project).map { ["the footage is \($0.title) fps; use that with eday format --fps \($0.title)"] } ?? [])
    }

    /// The footage's own rate, when the video has another.
    public static func offer(_ project: Project) -> FrameRate? { project.footageRate.flatMap { $0.rawValue == project.format.fps ? nil : $0 } }

    static func line(_ format: EditDayCore.Format) -> String {
        let shape = format.shape.map { "\($0.rawValue), " } ?? ""
        return "\(shape)\(Format.size(format.width, format.height)), \(Format.number(format.fps)) fps"
    }
}
