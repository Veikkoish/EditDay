import Foundation

/// Edits that touch several timeline items at once (group delete, group move, duplicate). One call = one project mutation.
public enum PrecisionGroup {
    private typealias Failure = PrecisionPicture.Failure
    private static let epsilon = 1e-9

    /// Returns false for edits that are not group edits.
    public static func apply(_ edit: PrecisionEdit, project: inout Project, timeline: RenderTimeline,
                             ripple mode: PrecisionRipple = .standard) throws -> Bool {
        switch edit {
        case .delete(.audio(let id)):
            try deleteMany([.audio(id)], project: &project, timeline: timeline)
            return true
        case .deleteMany(let targets):
            try deleteMany(targets, project: &project, timeline: timeline, ripple: mode)
            return true
        case .moveMany(let targets, let delta):
            try moveMany(targets, by: delta, project: &project, timeline: timeline)
            return true
        case .duplicateGraphic(let id, let frame):
            try duplicate(id, startFrame: frame, project: &project, timeline: timeline)
            return true
        default:
            return false
        }
    }

    /// All-or-nothing: an unknown target or a selection that would remove every picture throws and changes nothing.
    /// Captions and graphics go first, without ripple. Pictures then go from the right, so each earlier
    /// picture's output range is still valid when its turn comes, and the timeline ripples once per gap.
    private static func deleteMany(_ targets: Set<PrecisionTarget>, project: inout Project,
                                   timeline: RenderTimeline, ripple mode: PrecisionRipple = .standard) throws {
        guard !targets.isEmpty else { throw Failure("Nothing selected.") }
        var pictures = Set<String>(), graphics = Set<String>(), captions = Set<String>()
        var audio = Set<UUID>()
        for target in targets {
            switch target {
            case .picture(let id): pictures.insert(id)
            case .graphic(let id): graphics.insert(id)
            case .caption(let id): captions.insert(id)
            case .audio(let id): audio.insert(id)
            }
        }
        let cuts = TimelineBuilder.effectiveCuts(project)
        let map = TimelineMap(cuts: cuts)
        let entries = map.entries.filter { pictures.contains($0.cutID) }
        guard entries.count == pictures.count, pictures.isSubset(of: Set(cuts.map(\.id))) else {
            throw Failure("Picture no longer available.")
        }
        guard graphics.isSubset(of: Set(project.cutaways.map(\.id))),
              graphics.isSubset(of: Set(timeline.cutaways.map(\.id))) else {
            throw Failure("Graphic no longer available.")
        }
        let cards = timeline.captions.filter { captions.contains($0.id) }
        guard cards.count == captions.count, cards.allSatisfy({ $0.origin != nil }) else {
            throw Failure("Caption no longer available.")
        }

        guard audio.isSubset(of: Set((project.audioMix?.tracks ?? []).map(\.id))) else {
            throw Failure("Audio no longer available.")
        }
        project.audioMix?.tracks.removeAll { audio.contains($0.id) }
        project.cutaways.removeAll { graphics.contains($0.id) }
        // An automatic card is hidden by its origin, which would also hide split siblings: keep those as manual cards.
        let hidden = Set(cards.filter { !$0.isManual }.compactMap(\.origin))
        for origin in hidden.sorted() where !project.captions.suppressed.contains(origin) {
            project.captions.suppressed.append(origin)
        }
        let existing = Set(project.captions.manual.map(\.id))
        for var sibling in timeline.captions
        where sibling.origin.map(hidden.contains) == true && !captions.contains(sibling.id)
            && !sibling.isManual && !existing.contains(sibling.id) {
            sibling.manual = true
            project.captions.manual.append(sibling)
        }
        project.captions.manual.removeAll { captions.contains($0.id) }

        if !entries.isEmpty {
            let before = project
            project.cuts = cuts.filter { !pictures.contains($0.id) }
            project.timelineCleared = project.cuts.isEmpty ? true : nil
            PrecisionPicture.placeAfterRemoval(&project.cuts, original: map, removed: pictures)
            for entry in entries.sorted(by: { $0.outputStart > $1.outputStart }) {
                PrecisionPicture.ripple(&project, entry.outputStart..<entry.outputEnd, strict: mode == .everything)
            }
            if mode == .everything { ExtractedSound.follow(&project, from: before) }
        }
    }

    private static func duplicate(_ id: String, startFrame: Int, project: inout Project,
                                  timeline: RenderTimeline) throws {
        guard let index = project.cutaways.firstIndex(where: { $0.id == id }),
              let item = timeline.cutaways.first(where: { $0.id == id }) else {
            throw Failure("Graphic no longer available.")
        }
        let grid = FrameGrid(fps: timeline.fps)
        let length = item.outputEnd - item.outputStart
        let first = max(0, grid.seconds(startFrame))
        func occupied(_ lane: Int) -> [(Double, Double)] {
            timeline.cutaways.filter { $0.lane == lane }.map { ($0.outputStart, $0.outputEnd) }.sorted { $0.0 < $1.0 }
        }
        func fits(_ t: Double, lane: Int) -> Bool {
            !occupied(lane).contains { t + length > $0.0 + epsilon && t < $0.1 - epsilon }
        }
        /// First frame-aligned start at or after `first` where the lane has room.
        func firstFree(lane: Int) -> Double? {
            var t = first
            for span in occupied(lane) where t + length > span.0 + epsilon && t < span.1 - epsilon {
                t = ceil(span.1 * grid.fps - epsilon) / grid.fps
            }
            return fits(t, lane: lane) ? t : nil
        }
        let same = item.lane, other = item.lane < 0 ? item.lane : 1 - min(max(item.lane, 0), 1)
        let spot: (t: Double, lane: Int)
        if fits(first, lane: same) {
            spot = (first, same)
        } else if fits(first, lane: other) {
            spot = (first, other)
        } else if let t = firstFree(lane: same) {
            spot = (t, same)
        } else if let t = firstFree(lane: other) {
            spot = (t, other)
        } else {
            throw Failure("No free room for a copy of this graphic.")
        }
        var piece = project.cutaways[index]
        piece.id = UUID().uuidString
        piece.lane = spot.lane
        piece.mediaOffset = item.mediaOffset
        if piece.motionRange == nil { piece.motionRange = item.outputStart...item.outputEnd }
        let span = spot.t...(spot.t + length)
        piece.manualRange = span
        let map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(project))
        if let source = TimelineBuilder.talentSource(project)?.id {
            if case .t = piece.start, let t = PrecisionOverlay.sourceTime(span.lowerBound, map, source) { piece.start = .t(t) }
            if case .t = piece.end, let t = PrecisionOverlay.sourceTime(span.upperBound, map, source) { piece.end = .t(t) }
        }
        project.cutaways.insert(piece, at: index + 1)
    }
}
