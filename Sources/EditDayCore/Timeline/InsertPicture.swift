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
                var right = cuts[i]
                right.id = CutEditor.freshId(&ids)
                right.in = entry.sourceIn + leftLength
                if positioned { right.outputStart = at }
                cuts[i].out = right.in
                cuts.insert(right, at: i + 1)
                index = i + 1
                break
            }
        }
        if !project.sources.contains(where: { $0.id == source.id }) { project.sources.append(source) }
        ripple(&project, at..<at, length)
        if var audio = project.audioMix {
            for i in audio.tracks.indices where audio.tracks[i].referenceSource == nil && audio.tracks[i].offset >= at {
                audio.tracks[i].offset += length
            }
            project.audioMix = audio
        }
        if positioned {
            for i in cuts.indices {
                if let start = cuts[i].outputStart, start >= at - 1e-9 { cuts[i].outputStart = start + length }
            }
        }
        cuts.insert(Cut(id: CutEditor.freshId(&ids), source: source.id, in: 0, out: length,
                        outputStart: positioned ? at : nil), at: index)
        project.cuts = cuts
    }
}
