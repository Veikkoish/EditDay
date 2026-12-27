import Foundation

extension PrecisionGroup {
    /// The largest part of `delta` that keeps every item of the group at or after 0.
    public static func clampedMove(_ delta: Double, starts: [Double]) -> Double {
        max(delta, -max(0, starts.min() ?? 0))
    }

    /// Moves every target by the same time in one mutation; tracks and spacing inside the group stay as they are.
    /// Items collide only with items outside the group. Throws without changing `project` when one does not fit.
    static func moveMany(_ targets: Set<PrecisionTarget>, by delta: Double, project: inout Project,
                         timeline: RenderTimeline) throws {
        guard !targets.isEmpty, delta.isFinite else { throw PrecisionPicture.Failure("Nothing selected.") }
        var edited = project
        // Pictures first: they pin the overlays where they are, then the selected overlays move from there.
        try movePictures(targets, by: delta, project: &edited, timeline: timeline)
        try moveGraphics(targets, by: delta, project: &edited, timeline: timeline)
        try moveCaptions(targets, by: delta, project: &edited, timeline: timeline)
        for case .audio(let id) in targets {
            guard let index = edited.audioMix?.tracks.firstIndex(where: { $0.id == id }) else {
                throw PrecisionPicture.Failure("Audio no longer available.")
            }
            // Linked sound follows its picture.
            if edited.audioMix?.tracks[index].referenceSource == nil { edited.audioMix?.tracks[index].offset += delta }
        }
        project = edited
    }

    private static func movePictures(_ targets: Set<PrecisionTarget>, by delta: Double, project: inout Project,
                                     timeline: RenderTimeline) throws {
        let ids = Set(targets.compactMap { if case .picture(let id) = $0 { id } else { nil } })
        guard !ids.isEmpty else { return }
        var cuts = TimelineBuilder.effectiveCuts(project)
        let map = TimelineMap(cuts: cuts, minimumDuration: project.timelineEnd ?? 0)
        guard map.entries.count == cuts.count, ids.isSubset(of: Set(cuts.map(\.id))) else {
            throw PrecisionPicture.Failure("Picture no longer available.")
        }
        let still = map.entries.filter { !ids.contains($0.cutID) }.map { $0.outputStart...$0.outputEnd }
        for index in cuts.indices {
            let entry = map.entries[index]
            cuts[index].outputStart = entry.outputStart
            guard ids.contains(cuts[index].id) else { continue }
            let span = try shifted(entry.outputStart, entry.outputEnd, by: delta)
            guard !collides(span, still) else { throw PrecisionPicture.Failure("Another picture occupies that time.") }
            cuts[index].outputStart = span.lowerBound
        }
        PrecisionPicture.pinOverlays(&project, to: timeline)
        project.cuts = cuts.sorted { ($0.outputStart ?? 0) < ($1.outputStart ?? 0) }
        project.timelineEnd = map.duration
    }

    private static func moveGraphics(_ targets: Set<PrecisionTarget>, by delta: Double, project: inout Project,
                                     timeline: RenderTimeline) throws {
        let map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(project))
        let source = TimelineBuilder.talentSource(project)?.id
        for case .graphic(let id) in targets {
            guard let index = project.cutaways.firstIndex(where: { $0.id == id }),
                  let item = timeline.cutaways.first(where: { $0.id == id }) else {
                throw PrecisionPicture.Failure("Graphic no longer available.")
            }
            let span = try shifted(item.outputStart, item.outputEnd, by: delta)
            let still = timeline.cutaways.filter { $0.lane == item.lane && !targets.contains(.graphic($0.id)) && !item.meets($0) }
            guard !collides(span, still.map { $0.outputStart...max($0.outputStart, $0.outputEnd) }) else {
                throw PrecisionPicture.Failure("Another graphic occupies that lane.")
            }
            var piece = project.cutaways[index]
            if piece.motionRange == nil { piece.motionRange = item.outputStart...item.outputEnd }
            piece.manualRange = span
            if let source {
                if case .t = piece.start, let t = PrecisionOverlay.sourceTime(span.lowerBound, map, source) { piece.start = .t(t) }
                if case .t = piece.end, let t = PrecisionOverlay.sourceTime(span.upperBound, map, source) { piece.end = .t(t) }
            }
            project.cutaways[index] = piece
        }
    }

    private static func moveCaptions(_ targets: Set<PrecisionTarget>, by delta: Double, project: inout Project,
                                     timeline: RenderTimeline) throws {
        let cards = timeline.captions.filter { targets.contains(.caption($0.id)) }
        let wanted = targets.count { if case .caption = $0 { true } else { false } }
        guard cards.count == wanted, cards.allSatisfy({ $0.origin != nil }) else {
            throw PrecisionPicture.Failure("Caption no longer available.")
        }
        guard !cards.isEmpty else { return }
        let still = timeline.captions.filter { !targets.contains(.caption($0.id)) }
        let moved = try cards.map { card in
            let span = try shifted(card.start, card.end, by: delta)
            guard !collides(span, still.map { $0.start...max($0.start, $0.end) }) else {
                throw PrecisionPicture.Failure("Another caption occupies that time.")
            }
            var piece = card
            piece.identity = card.id
            piece.start = span.lowerBound
            piece.end = span.upperBound
            piece.tokens = card.tokens?.map { .init(text: $0.text, start: $0.start + delta) }
            piece.manual = true
            return piece
        }
        // A generated card is hidden by its origin, which also hides split siblings: keep those as manual cards.
        let hidden = Set(cards.filter { !$0.isManual }.compactMap(\.origin))
        for origin in hidden.sorted() where !project.captions.suppressed.contains(origin) {
            project.captions.suppressed.append(origin)
        }
        let existing = Set(project.captions.manual.map(\.id))
        for var sibling in still
        where sibling.origin.map(hidden.contains) == true && !sibling.isManual && !existing.contains(sibling.id) {
            sibling.manual = true
            project.captions.manual.append(sibling)
        }
        project.captions.manual.removeAll { targets.contains(.caption($0.id)) }
        project.captions.manual += moved
    }

    private static func shifted(_ start: Double, _ end: Double, by delta: Double) throws -> ClosedRange<Double> {
        guard start + delta >= -1e-9 else { throw PrecisionPicture.Failure("The selection cannot start before 0.") }
        let from = max(0, start + delta)
        return from...(from + max(0, end - start))
    }

    private static func collides(_ span: ClosedRange<Double>, _ others: [ClosedRange<Double>]) -> Bool {
        others.contains { span.upperBound > $0.lowerBound + 1e-9 && span.lowerBound < $0.upperBound - 1e-9 }
    }
}
