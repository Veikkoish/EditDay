import Foundation

/// Changes how fast main-track clips play. What sits over or after them stays with the same footage. Pure.
public enum ClipSpeedEditing {
    /// Returns how many clips matched; 0 leaves the project untouched. A project without cuts gets its whole
    /// recording as one. Composition sections follow the footage too.
    public static func setSpeed(_ speed: Double, ids: Set<String>, project: inout Project) -> Int {
        change(ids, project: &project) { $0.speed = speed == 1 ? nil : speed }
    }

    /// Sets or, with nil, removes a ramp. `make` gets each clip, as a preset lies differently on each.
    public static func setRamp(ids: Set<String>, project: inout Project, make: (Cut) -> SpeedRamp?) -> Int {
        change(ids, project: &project) { $0.ramp = make($0) }
    }

    private static func change(_ ids: Set<String>, project: inout Project, _ change: (inout Cut) -> Void) -> Int {
        let old = TimelineBuilder.effectiveCuts(project)
        let matching = old.filter { ids.contains($0.id) && $0.freeze == nil }.count
        guard matching > 0 else { return 0 }
        let before = TimelineMap(cuts: old)
        var cuts = old, shift = 0.0
        for i in cuts.indices {
            let entry = before.entries.first { $0.cutID == cuts[i].id }
            // A placed clip keeps its distance to the clip before it.
            if cuts[i].outputStart != nil, let entry { cuts[i].outputStart = entry.outputStart + shift }
            guard ids.contains(cuts[i].id), cuts[i].freeze == nil else { continue }
            change(&cuts[i])
            if let entry { shift += cuts[i].pace.length(from: entry.sourceIn, to: max(entry.sourceIn, entry.sourceOut)) - entry.duration }
        }
        let after = TimelineMap(cuts: cuts)
        project.cuts = cuts
        if let end = project.timelineEnd { project.timelineEnd = max(0, end + shift) }
        guard before.entries.count == after.entries.count else { return matching }
        moveOverlays(&project) { time in moved(time, from: before, to: after) }
        return matching
    }

    /// Where the footage shown at `time` plays now. Gaps keep their length.
    static func moved(_ time: Double, from before: TimelineMap, to after: TimelineMap) -> Double {
        guard let i = before.entries.lastIndex(where: { $0.outputStart <= time + 1e-9 }) else { return time }
        let old = before.entries[i], new = after.entries[i]
        guard time < old.outputEnd else { return new.outputEnd + time - old.outputEnd }
        let at = max(0, time - old.outputStart)
        guard old.pace.ramp != nil || new.pace.ramp != nil else { return new.outputStart + at * old.pace.speed / new.pace.speed }
        return new.outputStart + new.pace.length(from: new.sourceIn, to: old.pace.source(from: old.sourceIn, after: at))
    }

    private static func moveOverlays(_ project: inout Project, _ moved: (Double) -> Double) {
        AudioRipple.move(&project, moved)
        project.compositionSections = project.compositionSections?.compactMap { section in
            var out = section
            out.startMs = Int((moved(Double(section.startMs) / 1000) * 1000).rounded())
            out.endMs = Int((moved(Double(section.endMs) / 1000) * 1000).rounded())
            return out.endMs > out.startMs ? out : nil
        }
        let ranges = project.cutaways.map { (lane: $0.lane, range: $0.manualRange) }
        for i in project.cutaways.indices {
            guard let range = project.cutaways[i].manualRange else { continue }
            // An overlay plays at its own speed, so it keeps its length unless the next one on its track is in the way.
            let start = moved(range.lowerBound)
            let next = ranges.filter { $0.lane == ranges[i].lane }.compactMap(\.range?.lowerBound)
                .filter { $0 >= range.upperBound - 1e-9 }.min().map(moved)
            project.cutaways[i].manualRange = start...min(start + range.upperBound - range.lowerBound, max(start, next ?? .infinity))
        }
        for i in project.captions.manual.indices {
            // Captions follow the speech.
            project.captions.manual[i].start = moved(project.captions.manual[i].start)
            project.captions.manual[i].end = moved(project.captions.manual[i].end)
            project.captions.manual[i].tokens = project.captions.manual[i].tokens?.map { $0.at(moved($0.start)) }
        }
    }
}
