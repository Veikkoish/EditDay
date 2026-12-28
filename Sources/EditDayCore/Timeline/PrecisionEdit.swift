import Foundation

public struct FrameGrid: Equatable, Sendable {
    public let fps: Double
    public init(fps: Double) { self.fps = fps.isFinite && fps > 0 ? fps : 30 }
    public func frame(at time: Double) -> Int { Int(exactly: (time * fps).rounded()) ?? 0 }
    public func seconds(_ frame: Int) -> Double { Double(frame) / fps }
    public func lastFrame(duration: Double) -> Int {
        max(0, Int(exactly: ceil(duration * fps - 1e-9) - 1) ?? 0)
    }
}

public enum PrecisionTarget: Hashable, Sendable {
    case picture(String), graphic(String), caption(String), audio(UUID)
}

public enum PrecisionEdge: Hashable, Sendable { case start, end }

public enum PrecisionEdit: Equatable, Sendable {
    case joinPictures(Set<String>)
    case split(PrecisionTarget, Int)
    case trim(PrecisionTarget, PrecisionEdge, Int)
    case moveGraphic(String, startFrame: Int, lane: Int)
    case movePicture(String, startFrame: Int)
    case pictureToVideo(String, startFrame: Int, lane: Int)
    case videoToPicture(String, startFrame: Int)
    case delete(PrecisionTarget)
    /// Every target in ONE mutation: pictures ripple once, captions and graphics are removed in place.
    case deleteMany(Set<PrecisionTarget>)
    /// Moves every target by the same number of seconds in ONE mutation; each stays on its track.
    case moveMany(Set<PrecisionTarget>, by: Double)
    /// Copies a graphic to the first free spot at or after `startFrame` (same lane first, then the other lane).
    case duplicateGraphic(String, startFrame: Int)
}

public enum PrecisionPicture {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    /// Returns false for edits owned by the overlay editor.
    public static func apply(_ edit: PrecisionEdit, project: inout Project, timeline: RenderTimeline? = nil,
                             ripple mode: PrecisionRipple = .standard) throws -> Bool {
        if case .joinPictures(let ids) = edit {
            var cuts = TimelineBuilder.effectiveCuts(project)
            let indices = cuts.indices.filter { ids.contains(cuts[$0].id) }
            guard ids.count >= 2, indices.count == ids.count,
                  let first = indices.first, let last = indices.last,
                  last - first + 1 == indices.count else {
                throw Failure("Command-click adjacent picture clips to join them.")
            }
            let entries = TimelineMap(cuts: cuts).entries
            guard entries.count == cuts.count else { throw Failure("Picture timing is invalid.") }
            for index in (first + 1)...last {
                let left = cuts[index - 1], right = cuts[index]
                guard left.source == right.source, left.freeze != nil || abs(left.out - right.in) <= 1e-9,
                      abs(entries[index - 1].outputEnd - entries[index].outputStart) <= 1e-9,
                      left.continues(into: right) else {
                    throw Failure("Join requires continuous footage from one source with matching clip settings.")
                }
            }
            for index in (first + 1)...last { cuts[first].append(cuts[index]) }
            cuts.removeSubrange((first + 1)...last)
            project.cuts = cuts
            return true
        }
        let id: String
        switch edit {
        case .split(.picture(let key), _), .trim(.picture(let key), _, _), .delete(.picture(let key)):
            id = key
        default: return false
        }
        var cuts = TimelineBuilder.effectiveCuts(project)
        let map = TimelineMap(cuts: cuts, minimumDuration: project.timelineEnd ?? 0)
        guard map.entries.count == cuts.count, let i = cuts.firstIndex(where: { $0.id == id }),
              let entry = map.entries.first(where: { $0.cutID == id }),
              let source = project.sources.first(where: { $0.id == entry.sourceId })
        else { throw Failure("Picture no longer available.") }
        let grid = FrameGrid(fps: project.format.fps)
        let minimum = grid.seconds(1)
        let start = entry.outputStart, end = entry.outputEnd
        func sourceTime(_ output: Double) -> Double {
            entry.pace.source(from: entry.sourceIn, after: output - start)
        }
        switch edit {
        case .split(_, let frame):
            let time = grid.seconds(frame)
            guard time - start >= minimum - 1e-9, end - time >= minimum - 1e-9 else {
                throw Failure("Place the playhead at least one frame inside both picture edges.")
            }
            var right = cuts[i].piece(first: false)
            var ids = Set(cuts.map(\.id))
            right.id = CutEditor.freshId(&ids)
            right.in = entry.cutTime(atOutput: time)
            if right.outputStart != nil { right.outputStart = time }
            cuts[i] = cuts[i].piece(last: false)
            cuts[i].out = right.in
            cuts.insert(right, at: i + 1)
        case .delete:
            let before = project
            cuts.remove(at: i)
            project.timelineCleared = cuts.isEmpty ? true : nil
            placeAfterRemoval(&cuts, original: map, removed: [id])
            ripple(&project, start..<end, strict: mode == .everything)
            if mode == .everything {
                project.cuts = cuts
                ExtractedSound.follow(&project, from: before)
                cuts = project.cuts
            }
        case .trim(_, let edge, let frame) where mode == .everything:
            try trimRippling(i, edge, to: grid.seconds(frame), cuts: &cuts, map: map, sourceDuration: source.duration,
                             minimum: minimum, project: &project)
        case .trim(_, let edge, let frame):
            let proposed = grid.seconds(frame)
            let old = edge == .start ? start : end
            let new: Double
            let previousEnd = i > 0 ? map.entries[i - 1].outputEnd : 0
            let nextStart = i + 1 < map.entries.count ? map.entries[i + 1].outputStart : .infinity
            if edge == .start {
                new = max(previousEnd, start - entry.roomBefore, min(proposed, end - minimum))
                cuts[i].in = sourceTime(new)
                cuts[i].outputStart = new
            } else {
                new = min(nextStart, end + entry.roomAfter(source.duration), max(proposed, start + minimum))
                cuts[i].out = sourceTime(new)
            }
            guard abs(old - new) > 1e-9, entry.pace.length(from: cuts[i].in, to: cuts[i].out) >= minimum - 1e-9
            else { throw Failure("Picture edge is already at its limit.") }
            cuts[i].settleStill()
            for n in cuts.indices where n != i || edge != .start {
                cuts[n].outputStart = map.entries[n].outputStart
            }
            if let timeline { pinOverlays(&project, to: timeline) }
            project.timelineEnd = map.duration
        default: return false
        }
        project.cuts = cuts
        if case .trim = edit, project.compositionSections != nil {
            // Persist the same bounds used by the renderer so a later extension cannot revive trimmed sections.
            let bounded = TimelineBuilder.build(project: project, words: nil, captions: nil, style: CaptionStyle())
            project.compositionSections = bounded.compositionSections.isEmpty ? nil : bounded.compositionSections
        }
        return true
    }

    static func placeAfterRemoval(_ cuts: inout [Cut], original: TimelineMap, removed: Set<String>) {
        guard cuts.contains(where: { $0.outputStart != nil }) else { return }
        var shift = 0.0
        let remaining = Dictionary(uniqueKeysWithValues: cuts.indices.map { (cuts[$0].id, $0) })
        for entry in original.entries {
            if removed.contains(entry.cutID) { shift += entry.duration }
            else if let i = remaining[entry.cutID] { cuts[i].outputStart = entry.outputStart - shift }
        }
    }

    /// Resolve source-anchored overlays before changing V1 so their output positions stay fixed.
    static func pinOverlays(_ project: inout Project, to timeline: RenderTimeline) {
        for i in project.cutaways.indices {
            if let item = timeline.cutaways.first(where: { $0.id == project.cutaways[i].id }) {
                project.cutaways[i].manualRange = item.outputStart...item.outputEnd
            }
        }
        let generated = timeline.captions.filter { !$0.isManual }
        for var caption in generated {
            if let origin = caption.origin, !project.captions.suppressed.contains(origin) {
                project.captions.suppressed.append(origin)
            }
            caption.manual = true
            project.captions.manual.append(caption)
        }
    }

    static func ripple(_ project: inout Project, _ removed: Range<Double>, _ inserted: Double = 0,
                       adjustSections: Bool = true, restoring: Bool = false, strict: Bool = false) {
        if let end = project.timelineEnd {
            project.timelineEnd = max(0, max(removed.lowerBound, end - (removed.upperBound - removed.lowerBound)) + inserted)
        }
        PrecisionOverlay.ripple(project: &project, removed: removed, insertedDuration: inserted)
        AudioRipple.move(&project, restoring: restoring, strict: strict) { time in
            time < removed.lowerBound - 1e-9 ? time
                : max(time, removed.upperBound) - (removed.upperBound - removed.lowerBound) + inserted
        }
        guard adjustSections else { return }
        func adjust(_ ms: Int, start: Bool) -> Int {
            let time = Double(ms) / 1000
            let at = removed.lowerBound
            if time < at - 1e-9 || (!start && time <= at + 1e-9) { return ms }
            return Int(((max(at, time - (removed.upperBound - at)) + inserted) * 1000).rounded())
        }
        project.compositionSections = project.compositionSections?.compactMap { original in
            var section = original
            section.startMs = adjust(section.startMs, start: true)
            section.endMs = adjust(section.endMs, start: false)
            return section.endMs > section.startMs ? section : nil
        }
    }
}

extension PrecisionPicture {
    /// Moves output-time items after words were cut or restored. Only for edits that remove or add footage of the
    /// recording: other clip changes (inserting, reversing, speed) move what they need to themselves.
    /// Word removal affects every occurrence. Restore adds only previously absent footage.
    /// Walk the longer timeline backwards so earlier output coordinates remain stable.
    public static func rippleTranscript(_ project: inout Project, from before: Project) {
        let cuts = TimelineBuilder.effectiveCuts(before)
        project.cuts = CutEditor.keepingGaps(project.cuts, from: cuts)
        // Otherwise no cuts at all means the whole recording, and nothing below would see that it is gone.
        if project.cuts.isEmpty { project.timelineCleared = true }
        let old = TimelineMap(cuts: cuts), new = TimelineMap(cuts: project.cuts)
        let restoring = new.duration > old.duration
        let longer = restoring ? new : old
        let shorter = restoring ? old : new
        var gaps: [Range<Double>] = []
        let kept = Dictionary(uniqueKeysWithValues: Set(longer.entries.map(\.sourceId)).map { ($0, shorter.keptRanges(for: $0)) })
        let repeated = Set(kept.keys.filter { !restoring && old.playsTwice($0) })
        // Words are cut and restored, never a still: it has none.
        for entry in longer.entries where !entry.isFrozen {
            var cursor = entry.sourceIn
            func gap(to end: Double) {
                guard end > cursor + 1e-9 else { return }
                gaps.append(entry.output(atSource: cursor)..<entry.output(atSource: end))
            }
            let stayed = repeated.contains(entry.sourceId) ? pieces(of: entry, on: old, among: shorter) : kept[entry.sourceId] ?? []
            for kept in stayed where kept.upperBound > cursor {
                gap(to: min(kept.lowerBound, entry.sourceOut))
                cursor = max(cursor, kept.upperBound)
                if cursor >= entry.sourceOut { break }
            }
            gap(to: entry.sourceOut)
        }
        var delta = longer.duration - shorter.duration
        for gap in gaps.reversed() {
            if restoring {
                let length = gap.upperBound - gap.lowerBound
                delta -= length
                let at = gap.lowerBound - delta
                ripple(&project, at..<at, length, adjustSections: false, restoring: true)
            } else {
                ripple(&project, gap, adjustSections: false)
            }
        }
        ExtractedSound.follow(&project, from: before)
        project.remapSections(from: before)
    }

    /// One recording in its own order at its own speed, without gaps: only then can `replaceCuts` follow the footage.
    public static func playsInOrder(_ project: Project) -> Bool {
        let clips = TimelineMap(cuts: TimelineBuilder.effectiveCuts(project)).entries
        return zip(clips, clips.dropFirst()).allSatisfy { $0.sourceOut <= $1.sourceIn + 1e-9 && abs($0.outputEnd - $1.outputStart) < 1e-6 }
            && clips.allSatisfy { $0.pace.isNormal && $0.sourceId == clips.first?.sourceId } && clips.first?.outputStart == 0
    }

    /// Puts a new cut list of one recording, `duration` seconds long, in place of the old one. What was placed on the footage moves
    /// along: first as if all of the recording were back, then for what the new cuts leave out.
    public static func replaceCuts(_ project: inout Project, with cuts: [Cut], duration: Double) {
        let stills = FreezeFrame.takeOut(of: &project)
        defer { FreezeFrame.putBack(stills, into: &project) }
        var before = project
        guard playsInOrder(project), let source = cuts.first?.source else {
            project.cuts = cuts
            project.remapSections(from: before)
            return
        }
        let end = TimelineBuilder.effectiveCuts(project).map(\.out).max() ?? 0
        project.cuts = [Cut(id: "all", source: source, in: 0, out: max(duration, end))]
        rippleTranscript(&project, from: before)
        before = project
        project.cuts = cuts
        rippleTranscript(&project, from: before)
    }

    /// What is left of one clip after a cut, for footage that plays in several places. A clip's first piece keeps its id
    /// and the others, with new ids, follow it.
    private static func pieces(of entry: TimelineMap.Entry, on old: TimelineMap, among new: TimelineMap) -> [ClosedRange<Double>] {
        guard let first = new.entries.firstIndex(where: { $0.cutID == entry.cutID }) else { return [] }
        let known = Set(old.entries.map(\.cutID))
        return new.entries[first...].enumerated().prefix { $0.offset == 0 || !known.contains($0.element.cutID) }
            .map { $0.element.sourceIn...$0.element.sourceOut }
    }
}
