import Foundation

extension RenderTimeline.Cutaway {
    /// Both are on one track at the same time already, which happens only where one was hidden when the other was placed. An edit
    /// must not refuse what it did not cause.
    public func meets(_ other: Self) -> Bool {
        lane == other.lane && outputStart < other.outputEnd - 1e-9 && outputEnd > other.outputStart + 1e-9
    }
}

/// `timeline` is `TimelineBuilder.Detailed.editing` in all precision edits: hidden items keep their places.
public enum PrecisionOverlay {
    private typealias Failure = PrecisionPicture.Failure
    private typealias Span = ClosedRange<Double>
    private static let epsilon = 1e-9

    public static func apply(_ edit: PrecisionEdit, project: inout Project, timeline: RenderTimeline) throws {
        let target: PrecisionTarget
        switch edit {
        case .joinPictures, .movePicture, .pictureToVideo, .videoToPicture: throw Failure("Select a graphic or caption.")
        case .delete(let t), .trim(let t, _, _), .split(let t, _): target = t
        case .moveGraphic(let id, _, _): target = .graphic(id)
        case .deleteMany, .moveMany, .duplicateGraphic: throw Failure("Group edits are applied by PrecisionGroup.")
        }
        switch target {
        case .graphic(let id):
            if case .delete = edit {
                guard project.cutaways.contains(where: { $0.id == id }) else { throw Failure("Graphic no longer available.") }
                project.cutaways.removeAll { $0.id == id }
                return
            }
            guard let index = project.cutaways.firstIndex(where: { $0.id == id }),
                  let item = timeline.cutaways.first(where: { $0.id == id }) else {
                throw Failure("Graphic no longer available.")
            }
            // The configured in-point is also the loop base. Only previously trimmed frames
            // can be revealed without changing which frame plays at the original start.
            let moving = item.kind == "video" || item.kind == "motion"
            let spans = try ranges(edit, item.outputStart, item.outputEnd, timeline,
                                   earliest: moving ? item.outputStart - item.mediaOffset : 0)
            var original = project.cutaways[index]
            if case .moveGraphic(_, _, let lane) = edit {
                guard lane >= -Cutaway.maxVideoTracks && lane <= 1 else { throw Failure("Invalid graphic lane.") }
                original.lane = lane
            }
            if original.motionRange == nil {
                original.motionRange = item.outputStart...item.outputEnd
            }
            let map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(project))
            let replacements = try spans.enumerated().map { n, span in
                guard !timeline.cutaways.contains(where: {
                    $0.id != id && $0.lane == original.lane && overlaps(span, $0.outputStart, $0.outputEnd) && !item.meets($0)
                }) else { throw Failure("Another graphic occupies that lane.") }
                var piece = original
                if n > 0 { piece.id = UUID().uuidString }
                piece.manualRange = span
                if spans.count == 2 {
                    piece.fades = n == 0 ? original.fades?.halves.left : original.fades?.halves.right
                    if n == 0 { piece.animateOut = nil } else { piece.animateIn = nil }
                }
                if case .moveGraphic = edit {} else {
                    piece.mediaOffset = max(0, original.mediaOffset + span.lowerBound - item.outputStart)
                }
                if let source = TimelineBuilder.talentSource(project)?.id {
                    // Preserve transcript anchors. Refresh time anchors only on an unambiguous source.
                    if case .t = piece.start, let t = sourceTime(span.lowerBound, map, source) { piece.start = .t(t) }
                    if case .t = piece.end, let t = sourceTime(span.upperBound, map, source) { piece.end = .t(t) }
                }
                return piece
            }
            project.cutaways.replaceSubrange(index...index, with: replacements)
        case .caption(let id):
            guard let item = timeline.captions.first(where: { $0.id == id }), let origin = item.origin else {
                throw Failure("Caption no longer available.")
            }
            let spans = try ranges(edit, item.start, item.end, timeline)
            var replacements = try spans.enumerated().map { n, span in
                guard !timeline.captions.contains(where: {
                    $0.id != id && overlaps(span, $0.start, $0.end)
                }) else { throw Failure("Another caption occupies that time.") }
                var piece = item
                if n > 0 { piece.identity = UUID().uuidString }
                piece.start = span.lowerBound
                piece.end = span.upperBound
                piece.manual = true
                return piece
            }
            if replacements.count == 2, let tokens = item.tokens {
                let left = tokens.prefix { $0.start < replacements[1].start - epsilon }
                let right = tokens.dropFirst(left.count)
                let lowercase = item.text == item.text.lowercased()
                let parts = [Array(left), Array(right)]
                // Generated captions never end in punctuation; a typed one keeps what was typed.
                let typed = item.text.last.map(TimelineBuilder.trailingPunctuation.contains) == true
                let texts = parts.map { part in
                    guard !typed else { return TextPieces.join(part.map(\.text)) }
                    let text = TimelineBuilder.cardText(part.map(\.text), lowercase: lowercase)
                    guard lowercase, !item.text.contains(text) else { return text }
                    // Turkish writes I and İ small in its own way; the caption shows which way it was.
                    let turkish = TimelineBuilder.cardText(part.map(\.text), lowercase: true, language: SpeechLanguage(stored: "tr"))
                    return item.text.contains(turkish) ? turkish : text
                }
                if texts.allSatisfy({ !$0.isEmpty }) {
                    for i in replacements.indices {
                        replacements[i].text = texts[i]
                        replacements[i].tokens = parts[i]
                    }
                }
            }
            if !item.isManual {
                project.captions.suppressed.append(origin)
                for var sibling in timeline.captions where sibling.origin == origin && sibling.id != id {
                    sibling.manual = true
                    project.captions.manual.append(sibling)
                }
            }
            project.captions.manual.removeAll { $0.id == id }
            project.captions.manual += replacements
        case .picture, .audio: throw Failure("Select a graphic or caption.")
        }
    }

    static func sourceTime(_ t: Double, _ map: TimelineMap, _ source: String) -> Double? {
        let entries = map.entries.filter { $0.outputStart <= t && t <= $0.outputEnd }
        guard entries.count == 1, let e = entries.first, !e.isFrozen, e.sourceId == source else { return nil }
        let time = e.pace.source(from: e.sourceIn, after: t - e.outputStart)
        return map.entries.filter { !$0.isFrozen && $0.sourceId == source && $0.sourceIn <= time && time <= $0.sourceOut }.count == 1
            ? time : nil
    }

    private static func overlaps(_ span: Span, _ start: Double, _ end: Double) -> Bool {
        span.upperBound > start + epsilon && span.lowerBound < end - epsilon
    }

    private static func ranges(_ edit: PrecisionEdit, _ start: Double, _ end: Double,
                               _ timeline: RenderTimeline, earliest: Double = 0) throws -> [Span] {
        let grid = FrameGrid(fps: timeline.fps)
        let minimum = grid.seconds(1)
        func down(_ time: Double) -> Double { floor(time * grid.fps + epsilon) / grid.fps }
        func up(_ time: Double) -> Double { ceil(time * grid.fps - epsilon) / grid.fps }
        var a = start, b = end
        switch edit {
        case .joinPictures, .movePicture, .pictureToVideo, .videoToPicture: throw Failure("Select a graphic or caption.")
        case .deleteMany, .moveMany, .duplicateGraphic: throw Failure("Group edits are applied by PrecisionGroup.")
        case .delete: return []
        case .split(_, let frame):
            let time = grid.seconds(frame)
            guard time - start >= minimum - epsilon, end - time >= minimum - epsilon else {
                throw Failure("Place the playhead at least one frame inside the selected item.")
            }
            return [start...time, time...end]
        case .trim(_, .start, let frame):
            let limit = min(start, up(max(0, earliest)))
            a = max(limit, min(down(end - minimum), grid.seconds(frame)))
        case .trim(_, .end, let frame): b = max(up(start + minimum), grid.seconds(frame))
        case .moveGraphic(_, let frame, _):
            a = max(0, grid.seconds(frame))
            b = a + (end - start)
        }
        guard b - a >= minimum - epsilon else { throw Failure("Keep at least one frame.") }
        return [a...b]
    }

    public static func ripple(project: inout Project, removed: Range<Double>, insertedDuration: Double) {
        let a = removed.lowerBound, b = removed.upperBound
        func shift(_ t: Double, start: Bool) -> Double {
            if t < a - epsilon || (!start && t <= a + epsilon) { return t }
            return max(t, b) - (b - a) + insertedDuration
        }
        project.cutaways = project.cutaways.compactMap { item in
            guard let span = item.manualRange else { return item }
            let lo = shift(span.lowerBound, start: true), hi = shift(span.upperBound, start: false)
            guard hi > lo + epsilon else { return nil }
            var piece = item
            piece.manualRange = lo...hi
            if span.lowerBound >= a - epsilon, span.lowerBound < b, b > a {
                piece.mediaOffset += b - span.lowerBound
            }
            return piece
        }
        project.captions.manual = project.captions.manual.compactMap { item in
            var card = item
            card.start = shift(card.start, start: true)
            card.end = shift(card.end, start: false)
            card.tokens = item.tokens?.map { $0.at(shift($0.start, start: true)) }
            return card.end > card.start + epsilon ? card : nil
        }
    }
}
