import Foundation

extension PrecisionPicture {
    /// Insert a source on V1 and ripple decisions in output time, preserving source-anchored decisions.
    public static func insert(_ source: Source, into project: inout Project, at proposed: Double) throws {
        let grid = FrameGrid(fps: project.format.fps)
        guard proposed.isFinite, source.duration.isFinite, source.duration > 0,
              source.duration * grid.fps < Double(Int.max) else {
            throw Failure("Choose a video at least one frame long.")
        }
        let length = grid.seconds(Int((source.duration * grid.fps + 1e-7).rounded(.down)))
        guard length >= grid.seconds(1) else {
            throw Failure("Choose a video at least one frame long.")
        }
        if !project.sources.contains(where: { $0.id == source.id }) { project.sources.append(source) }
        try insert([Cut(id: "", source: source.id, in: 0, out: length)], into: &project, at: proposed)
    }

    /// Puts clips on V1 one after the other, with new ids and their own settings. In the middle of a clip that clip is divided; what comes
    /// later on every track makes room. Returns where they went.
    @discardableResult
    public static func insert(_ clips: [Cut], into project: inout Project, at proposed: Double) throws -> Range<Double> {
        let grid = FrameGrid(fps: project.format.fps)
        guard proposed.isFinite, !clips.isEmpty else { throw Failure("Choose a place on the timeline.") }
        guard clips.allSatisfy({ clip in project.sources.contains { $0.id == clip.source } }) else {
            throw Failure("The footage of a copied clip is no longer in the project.")
        }
        let added = TimelineMap(cuts: clips.map { var clip = $0; clip.outputStart = nil; return clip }), length = added.duration
        guard added.entries.count == clips.count, length.isFinite, added.entries.allSatisfy({ $0.duration > 0 }) else {
            throw Failure("A copied clip has no length.")
        }
        var cuts = TimelineBuilder.effectiveCuts(project)
        guard cuts.allSatisfy({ $0.in.isFinite && $0.out.isFinite && $0.out > $0.in }) else {
            throw Failure("Repair invalid picture ranges before inserting footage.")
        }
        let map = TimelineMap(cuts: cuts, minimumDuration: project.timelineEnd ?? 0)
        let positioned = project.timelineEnd != nil || cuts.contains { $0.outputStart != nil }
        if positioned {
            for i in cuts.indices { cuts[i].outputStart = map.entries[i].outputStart }
        }
        guard map.duration.isFinite else { throw Failure("Timeline duration is invalid.") }
        var at = min(map.duration, max(0, grid.seconds(grid.frame(at: min(map.duration, max(0, proposed))))))
        var index = cuts.count
        var ids = Set(cuts.map(\.id))
        for (i, entry) in map.entries.enumerated() {
            if at <= entry.outputStart + 1e-9 { index = i; break }
            if at < entry.outputEnd - 1e-9 {
                let leftLength = at - entry.outputStart, rightLength = entry.outputEnd - at
                if leftLength < grid.seconds(1) - 1e-9 { index = i; at = entry.outputStart; break }
                if rightLength < grid.seconds(1) - 1e-9 { index = i + 1; at = entry.outputEnd; break }
                var right = cuts[i].piece(first: false)
                right.id = CutEditor.freshId(&ids)
                right.in = entry.cutTime(atOutput: at)
                if positioned { right.outputStart = at }
                cuts[i] = cuts[i].piece(last: false)
                cuts[i].out = right.in
                cuts.insert(right, at: i + 1)
                index = i + 1
                break
            }
        }
        ripple(&project, at..<at, length)
        if positioned {
            for i in cuts.indices {
                if let start = cuts[i].outputStart, start >= at - 1e-9 { cuts[i].outputStart = start + length }
            }
        }
        cuts.insert(contentsOf: zip(clips, added.entries).enumerated().map { n, item in
            var clip = item.0
            clip.id = CutEditor.freshId(&ids)
            clip.outputStart = positioned ? at + item.1.outputStart : nil
            // It went from the clip before, which is another one now.
            if n == 0 { clip.transition = nil }
            return clip
        }, at: index)
        project.cuts = cuts
        project.timelineCleared = nil
        return at..<(at + length)
    }
}
