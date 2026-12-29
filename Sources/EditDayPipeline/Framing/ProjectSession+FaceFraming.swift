import EditDayCore
import EditDayMedia
import Foundation

/// How a V1 clip is framed, for the inspector and the command line.
public enum FaceFraming: Sendable, Equatable {
    /// The middle of the picture, as always.
    case middle
    /// The picture has the shape of the video, so there is nothing to choose.
    case fills
    /// Set to go with the face, shown in the middle until the file is measured.
    case notMeasured
    /// Set to go with the face, but no face was found in the file.
    case nobody
    /// Goes with the face; how often the framing moves in this clip.
    case follows(moves: Int)

    /// Reads a measurement the first time: not for the main thread.
    public static func of(_ cutID: String, in content: SessionContent) -> FaceFraming? {
        guard let segment = content.timeline.segments.first(where: { $0.cutID == cutID }) else { return nil }
        guard segment.followsFace == true else { return fills(segment.sourceId, segment.orientation, content.inputs, measured: true) == true ? .fills : .middle }
        guard let dir = content.inputs.projectDir, let file = FaceCache.file(segment.sourceId, content.inputs),
              FaceCache.track(of: file, projectDir: dir) != nil else { return .notMeasured }
        guard let path = FaceCache.path(of: segment, content.inputs) else { return .nobody }
        return fills(segment.sourceId, segment.orientation, content.inputs, measured: true) == true ? .fills : .follows(moves: path.moves(in: segment.shownRange))
    }

    /// Whether the picture fills the video without anything to choose; nil when its size is not known.
    static func fills(_ sourceID: String, _ orientation: ClipOrientation?, _ inputs: RenderInputs, measured: Bool) -> Bool? {
        var size = inputs.project.sources.first { $0.id == sourceID }?.display.map { (Double($0.width), Double($0.height)) }
        if size == nil, measured, let dir = inputs.projectDir, let file = FaceCache.file(sourceID, inputs) {
            size = FaceCache.track(of: file, projectDir: dir).map { ($0.width, $0.height) }
        }
        guard let size, size.0 > 0, size.1 > 0, inputs.timeline.width > 0, inputs.timeline.height > 0 else { return nil }
        let seen = (orientation ?? ClipOrientation()).cover(picture: size, frame: (Double(inputs.timeline.width), Double(inputs.timeline.height)))
        return min(seen.width, seen.height) > 0.98
    }
}

/// What became of the clips that were asked for.
public struct FaceFramingResult: Sendable, Equatable {
    public var snapshot: ProjectSnapshot
    public var changed: [String] = []
    /// They have the shape of the video.
    public var fills: [String] = []
    /// No face was found in their files.
    public var nobody: [String] = []
}

extension ProjectSession {
    /// Keeps the speaker's face in the frame of V1 clips, or shows their middle again; nil = all. One edit. The files are measured
    /// first, so when that fails or is cancelled nothing has changed. Command `reframe`.
    @discardableResult
    public func followFace(_ ids: [String]?, _ on: Bool, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> FaceFramingResult {
        let inputs = content.inputs, cuts = TimelineBuilder.effectiveCuts(inputs.project)
        for id in ids ?? [] where !cuts.contains(where: { $0.id == id }) { throw .user("No clip \(id) on V1.") }
        let asked = cuts.filter { ids?.contains($0.id) ?? true }
        var result = FaceFramingResult(snapshot: snapshot), wanted: [Cut] = []
        if on {
            wanted = try await Self.followable(asked, inputs, &result, progress: progress)
            guard !wanted.isEmpty else {
                throw .user(result.nobody.isEmpty ? "The picture has the shape of the video already, so there is nothing to reframe."
                    : "No face was found, so the middle of the picture stays in the frame.")
            }
        } else { wanted = asked }
        let targets = wanted
        result.changed = targets.filter { ($0.crop?.followsFace ?? false) != on }.map(\.id)
        guard !result.changed.isEmpty else { throw .user(on ? "The face is kept in the frame already." : "No clip follows a face.") }
        result.snapshot = try await edit(command: "reframe", expected: nil) { project, _ throws(PipelineError) in
            var cuts = TimelineBuilder.effectiveCuts(project)
            for clip in targets {
                // Measuring takes a while: the clip may be gone or show something else.
                guard let i = cuts.firstIndex(where: { $0.id == clip.id }), cuts[i].source == clip.source else {
                    throw .user("The clip changed meanwhile. Try again.")
                }
                cuts[i].crop = Crop.following(on, cuts[i].crop)
            }
            project.cuts = cuts
            return on ? "Face kept in the frame: \(counted(targets.count, "clip"))" : "Middle of the picture again: \(counted(targets.count, "clip"))"
        }
        return result
    }
}

extension ProjectSession {
    /// Those of `cuts` that can go with a face, after looking for one in their files. Notes the others in `result`.
    static func followable(_ cuts: [Cut], _ inputs: RenderInputs, _ result: inout FaceFramingResult,
                           progress: (@Sendable (Double) -> Void)?) async throws(PipelineError) -> [Cut] {
        guard let dir = inputs.projectDir else { throw .user("no project folder") }
        let open = cuts.filter { FaceFraming.fills($0.source, $0.orientation, inputs, measured: false) != true }
        var sources: [String] = [], wanted: [Cut] = []
        for cut in open where !sources.contains(cut.source) { sources.append(cut.source) }
        for (n, source) in sources.enumerated() {
            guard let file = FaceCache.file(source, inputs) else { continue }
            let count = Double(sources.count)
            let track = try await FaceCache.measure(file, projectDir: dir) { progress?((Double(n) + $0) / count) }
            let clips = open.filter { $0.source == source && FaceFraming.fills(source, $0.orientation, inputs, measured: true) != true }
            if track.speaker.isEmpty { result.nobody += clips.map(\.id) } else { wanted += clips }
        }
        let used = Set(result.nobody + wanted.map(\.id))
        result.fills = cuts.map(\.id).filter { !used.contains($0) }
        return wanted
    }
}

extension AgentEdits {
    /// `clips`: `V1:c3`…; empty = every clip on V1.
    public func reframe(_ clips: [String], _ on: Bool, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts(clips), opened = try await open()
        let made = try await opened.session.followFace(ids, on, progress: progress), content = await opened.session.content
        var lines: [String] = []
        if on {
            let moves = made.changed.map { id in
                if case .follows(let moves)? = FaceFraming.of(id, in: content) { moves } else { 0 }
            }
            if made.changed.count < 4 {
                lines = zip(made.changed, moves).map { "V1:\($0): the face stays in the frame, which moves \(counted($1, "time"))" }
            } else {
                lines = ["the face stays in the frame of \(counted(made.changed.count, "clip")), which moves \(counted(moves.reduce(0, +), "time")) in all"]
            }
            if !made.nobody.isEmpty { lines.append("no face found, so the middle stays: " + Self.named(made.nobody)) }
            if !made.fills.isEmpty { lines.append("has the shape of the video already: " + Self.named(made.fills)) }
        } else { lines = ["the middle of the picture again: " + Self.named(made.changed)] }
        lines[lines.count - 1] += " (v\(made.snapshot.version))"
        return AgentEditResult(version: made.snapshot.version, id: made.changed.count == 1 ? "V1:" + made.changed[0] : nil, lines: lines)
    }

    static func named(_ ids: [String]) -> String {
        ids.prefix(8).map { "V1:" + $0 }.joined(separator: ", ") + (ids.count > 8 ? " and \(ids.count - 8) more" : "")
    }
}
