import EditDayCore
import Foundation

/// Rendered Blender shots: a library source and its timeline clip, added and replaced together.
extension ProjectSession {
    struct BlenderPlaced: Sendable {
        var version: Int
        var source: String
        var id: String?
        var clip: RenderTimeline.Cutaway?
    }

    /// Adds `made` to the library and, unless it goes only there or the timeline is empty, shows it at `placement`.
    /// Applied to the project as it is now, not as it was when rendering began. Command `blender-add`.
    func addBlenderShot(_ made: Source, placement: BlenderPlacement, lane: Int?, name: String) async throws(PipelineError) -> BlenderPlaced {
        let known = Set(snapshot.project.cutaways.map(\.id))
        let saved = try await edit(command: "blender-add", expected: nil) { project, content throws(PipelineError) in
            var source = made
            if let same = project.sources.first(where: { $0.path == made.path }) { source = same } else {
                source.id = Ingest.nextId(in: project.sources)
                if project.sources.isEmpty, project.cuts.isEmpty { project.timelineCleared = true }
                project.sources.append(source)
            }
            guard content.duration > 0, let range = try BlenderShots.range(placement, content: content) else {
                return "blender \(name): added to the library"
            }
            let track = try Self.blenderLane(lane, for: range, content: content)
            var clip: Cutaway
            if case .words(let words) = placement {
                clip = Cutaway(id: CutawayEdit.nextID(project.cutaways), start: .word(words.lowerBound), end: .word(words.upperBound), kind: .video, asset: source.path)
            } else {
                // Placed by its output range; the source anchors are only a fallback (see `addTextCard`).
                let first = content.map.sourceTime(forOutput: range.lowerBound + 0.001)?.time ?? 0
                let last = content.map.sourceTime(forOutput: range.upperBound - 0.001)?.time ?? first
                clip = Cutaway(id: CutawayEdit.nextID(project.cutaways), start: .t(first), end: .t(max(first, last)), kind: .video, asset: source.path)
                clip.manualRange = range
            }
            clip.lane = track
            clip.name = Cutaway.cleanName(name)
            project.cutaways.append(clip)
            return "blender \(clip.id): \(name) at \(Format.number(range.lowerBound, 2)) s"
        }
        let id = saved.project.cutaways.last { !known.contains($0.id) && $0.asset == made.path }?.id
        return BlenderPlaced(version: saved.version, source: saved.project.sources.first { $0.path == made.path }?.id ?? "",
                             id: id, clip: content.timeline.cutaways.first { $0.id == id })
    }

    /// `wanted` if it is free over `range`; without a wish V2, else G1, else G2. (V3 is drawn under V2, so it would not show.)
    static func blenderLane(_ wanted: Int?, for range: ClosedRange<Double>?, content: SessionContent) throws(PipelineError) -> Int {
        guard let range else { return wanted ?? -1 }
        let taken = { (lane: Int) in
            content.timeline.cutaways.first {
                $0.lane == lane && $0.outputStart < range.upperBound - 1e-3 && $0.outputEnd > range.lowerBound + 1e-3
            }
        }
        let span = "\(Format.number(range.lowerBound, 2))–\(Format.number(range.upperBound, 2)) s"
        if let wanted {
            if let other = taken(wanted) { throw .user("\(Cutaway.laneName(wanted)) already shows \(other.id) during \(span)") }
            return wanted
        }
        guard let free = [-1, 0, 1].first(where: { taken($0) == nil }) else { throw .user("V2, G1 and G2 are all taken during \(span)") }
        return free
    }

    /// Moves source `old` and every clip that plays it to the new render `new`, showing the same moments. Trims, crop,
    /// marks, position and lane stay. Refused when the shot was changed meanwhile, or when the new file is too short for a
    /// clip. Command `blender-render`.
    @discardableResult
    func replaceBlenderShot(_ old: Source, with new: Source) async throws(PipelineError) -> ProjectSnapshot {
        guard let before = old.blender, let after = new.blender else { throw .user("source \(old.id) is not a Blender shot") }
        let shift = after.start - before.start
        return try await edit(command: "blender-render", expected: nil) { project, content throws(PipelineError) in
            guard let i = project.sources.firstIndex(where: { $0.id == old.id }) else { throw .user("source \(old.id) was removed while it was rendering") }
            guard project.sources[i].path == old.path, project.sources[i].blender == before else {
                throw .user("the shot \(old.id) changed while it was rendering; nothing was replaced")
            }
            let uses = BlenderUse.all(of: project.sources[i], project: project, timeline: content.timeline)
            let end = new.duration + 1 / (new.fps ?? 30)
            for use in uses where !use.loops && use.range.upperBound - shift > end {
                throw .user("the new render is too short: a clip shows the shot up to \(Format.number(use.range.upperBound + before.start, 2)) s, "
                    + "the file ends at \(Format.number(after.end, 2)) s. Shorten the clip or keep the duration")
            }
            let early = PipelineError.user("the new render starts after a clip that uses it; render the shot again")
            for k in project.cutaways.indices where project.cutaways[k].kind == .video && project.cutaways[k].asset == old.path {
                guard var moved = project.cutaways[k].movedToFile(startingLater: shift) else { throw early }
                moved.asset = new.path
                project.cutaways[k] = moved
            }
            for k in project.cuts.indices where project.cuts[k].source == old.id {
                guard var moved = project.cuts[k].movedToFile(startingLater: shift) else { throw early }
                moved.out = min(moved.out, new.duration)
                project.cuts[k] = moved
            }
            var source = new
            source.id = old.id
            source.extras = project.sources[i].extras
            project.sources[i] = source
            return "blender \(old.id): \(after.quality) render"
        }
    }
}
