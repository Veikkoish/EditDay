import EditDayCore

extension ProjectSession {
    /// Sets an overlay's start, length, in point and lane in one step; nil keeps what it has. Camera keys and
    /// highlights stay with the media moment they were set on. Command `overlay-place`.
    @discardableResult
    public func placeOverlay(id: String, start: Double? = nil, duration: Double? = nil, mediaIn: Double? = nil, lane: Int? = nil,
                             expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "overlay-place", expected: expected) { project, content throws(PipelineError) in
            try Self.place(id: id, start: start, duration: duration, mediaIn: mediaIn, lane: lane, project: &project, content: content)
            return "Placed overlay \(id)"
        }
    }

    static func place(id: String, start: Double?, duration: Double?, mediaIn: Double?, lane: Int?,
                      project: inout Project, content: SessionContent) throws(PipelineError) {
        guard [start, duration, mediaIn].allSatisfy({ $0.map { $0.isFinite && $0 >= 0 } ?? true }), duration != 0 else {
            throw .user("Invalid overlay timing.")
        }
        guard lane.map({ (-Cutaway.maxVideoTracks...1).contains($0) }) ?? true else { throw .user("Invalid video/graphics lane") }
        let index = try cutawayIndex(id, in: project)
        guard let shown = content.editing.cutaways.first(where: { $0.id == id }) else { throw .user("The overlay is not on the timeline: its words are cut.") }
        let from = start ?? shown.outputStart, length = duration ?? shown.duration
        // A hidden overlay may sit past the end, which is earlier without it.
        let end = max(content.duration, shown.outputEnd)
        guard from < end else { throw .user("The start is after the end of the video.") }
        let range = from...min(end, from + length)
        let target = lane ?? project.cutaways[index].lane
        let clash = content.editing.cutaways.contains {
            $0.id != id && $0.lane == target && $0.outputStart < range.upperBound - 1e-6 && $0.outputEnd > range.lowerBound + 1e-6 && !shown.meets($0)
        }
        guard !clash else { throw .user("Another overlay is already there on that track.") }
        project.cutaways[index].manualRange = range
        project.cutaways[index].lane = target
        if let mediaIn { project.cutaways[index].mediaOffset = mediaIn }
    }
}

extension ProjectSession {
    /// Names an overlay on the timeline; an empty name removes it. Command `overlay-name`.
    @discardableResult
    public func renameOverlay(id: String, name: String, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "overlay-name", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.cutawayIndex(id, in: project)
            project.cutaways[index].name = Cutaway.cleanName(name)
            return "Named overlay \(id) \"\(project.cutaways[index].title)\""
        }
    }
}
