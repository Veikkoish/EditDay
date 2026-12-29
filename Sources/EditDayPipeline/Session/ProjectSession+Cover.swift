import EditDayCore
import Foundation

extension ProjectSession {
    /// Makes the frame at `time` (timeline seconds) the cover. One undo step.
    @discardableResult
    public func setCover(at time: Double, expected: EditBase? = nil) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "cover", expected: expected) { project, content throws(PipelineError) in
            guard !content.timeline.segments.isEmpty else { throw .user("There is no picture to use as the cover.") }
            guard time.isFinite, time >= 0, time <= content.duration + 1e-6 else {
                throw .user("The video ends at \(Format.number(content.duration, 2)) s.")
            }
            let fps = max(content.timeline.fps, 1), last = max(0, content.duration - 1 / fps)
            var cover = VideoCover(at: min(time, last), in: content.map)
            cover.extras = project.cover?.extras ?? [:]
            guard cover != project.cover else { throw .user("That is the cover already.") }
            project.cover = cover
            return "Cover at \(Format.timestamp(cover.time))"
        }
    }

    @discardableResult
    public func removeCover(expected: EditBase? = nil) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "cover-remove", expected: expected) { project, _ throws(PipelineError) in
            guard project.cover != nil else { throw .user("No cover is chosen.") }
            project.cover = nil
            return "Cover removed"
        }
    }
}

/// `eday cover`.
extension AgentEdits {
    public func cover() async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        guard let place = opened.content.cover else {
            return AgentEditResult(version: opened.base.version, id: nil, lines: ["no cover chosen; eday cover set <seconds>"])
        }
        return AgentEditResult(version: opened.base.version, id: nil, lines: ["cover: the frame at \(Self.seconds(place.time)) s"]
            + (place.isMoved ? ["note: \(VideoCover.movedNote)"] : []))
    }

    public func setCover(at time: Double) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let saved = try await o.session.setCover(at: time, expected: o.base)
            return (saved, nil, "cover is the frame at \(Self.seconds(await o.session.content.cover?.time ?? time)) s; eday render saves it beside the video")
        }
    }

    public func removeCover() async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in (try await o.session.removeCover(expected: o.base), nil, "cover removed") }
    }

    private static func seconds(_ t: Double) -> String { Format.number(t, 2) }
}
