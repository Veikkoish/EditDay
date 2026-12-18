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
    case picture(String), graphic(String), caption(String)
}

public enum PrecisionEdge: Hashable, Sendable { case start, end }

public enum PrecisionEdit: Equatable, Sendable {
    case joinPictures(Set<String>)
    case split(PrecisionTarget, Int)
    case trim(PrecisionTarget, PrecisionEdge, Int)
    case moveGraphic(String, startFrame: Int, lane: Int)
    case delete(PrecisionTarget)
    /// Every target in ONE mutation: pictures ripple once, captions and graphics are removed in place.
    case deleteMany(Set<PrecisionTarget>)
    /// Copies a graphic to the first free spot at or after `startFrame` (same lane first, then the other lane).
    case duplicateGraphic(String, startFrame: Int)
}

public enum PrecisionPicture {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    /// Returns false for edits owned by the overlay editor.
    public static func apply(_ edit: PrecisionEdit, project: inout Project) throws -> Bool {
        if case .joinPictures(let ids) = edit {
            var cuts = TimelineBuilder.effectiveCuts(project)
            let indices = cuts.indices.filter { ids.contains(cuts[$0].id) }
            guard ids.count >= 2, indices.count == ids.count,
                  let first = indices.first, let last = indices.last,
                  last - first + 1 == indices.count else {
                throw Failure("Command-click adjacent picture clips to join them.")
            }
            for index in (first + 1)...last {
                let left = cuts[index - 1], right = cuts[index]
                guard left.source == right.source, abs(left.out - right.in) <= 1e-9,
                      left.crop == right.crop, left.extras == right.extras else {
                    throw Failure("Join requires continuous footage from one source with matching clip settings.")
                }
            }
            cuts[first].out = cuts[last].out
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
        let map = TimelineMap(cuts: cuts)
        guard let i = cuts.firstIndex(where: { $0.id == id }),
              let entry = map.entries.first(where: { $0.cutID == id }),
              let source = project.sources.first(where: { $0.id == entry.sourceId })
        else { throw Failure("Picture no longer available.") }
        let grid = FrameGrid(fps: project.format.fps)
        let minimum = grid.seconds(1)
        let start = entry.outputStart, end = entry.outputEnd
        let offset = entry.sourceIn - start
        switch edit {
        case .split(_, let frame):
            let time = grid.seconds(frame)
            guard time - start >= minimum - 1e-9, end - time >= minimum - 1e-9 else {
                throw Failure("Place the playhead at least one frame inside both picture edges.")
            }
            var right = cuts[i]
            var ids = Set(cuts.map(\.id))
            right.id = CutEditor.freshId(&ids)
            right.in = time + offset
            cuts[i].out = right.in
            cuts.insert(right, at: i + 1)
        case .delete:
            guard cuts.count > 1 else { throw Failure("The final picture cannot be deleted.") }
            cuts.remove(at: i)
            ripple(&project, start..<end)
        case .trim(_, let edge, let frame):
            let proposed = grid.seconds(frame) + offset
            let old = edge == .start ? start : end
            let new: Double
            if edge == .start {
                cuts[i].in = max(0, min(proposed, entry.sourceOut - minimum))
                new = cuts[i].in - offset
            } else {
                cuts[i].out = min(source.duration, max(proposed, entry.sourceIn + minimum))
                new = cuts[i].out - offset
            }
            guard abs(old - new) > 1e-9, cuts[i].out - cuts[i].in >= minimum - 1e-9
            else { throw Failure("Picture edge is already at its limit.") }
            if (new > old) == (edge == .start) {
                ripple(&project, min(old, new)..<max(old, new))
            } else {
                ripple(&project, old..<old, abs(new - old))
            }
        default: return false
        }
        project.cuts = cuts
        return true
    }

    static func ripple(_ project: inout Project, _ removed: Range<Double>, _ inserted: Double = 0) {
        PrecisionOverlay.ripple(project: &project, removed: removed, insertedDuration: inserted)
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
    /// Word removal affects every occurrence. Restore adds only previously absent footage.
    /// Walk the longer timeline backwards so earlier output coordinates remain stable.
    public static func rippleTranscript(_ project: inout Project, from before: Project) {
        let old = TimelineMap(cuts: TimelineBuilder.effectiveCuts(before))
        let new = TimelineMap(cuts: project.cuts)
        let restoring = new.duration > old.duration
        let longer = restoring ? new : old
        let shorter = restoring ? old : new
        var gaps: [Range<Double>] = []
        for entry in longer.entries {
            var cursor = entry.sourceIn
            func gap(to end: Double) {
                guard end > cursor + 1e-9 else { return }
                let offset = entry.outputStart - entry.sourceIn
                gaps.append((cursor + offset)..<(end + offset))
            }
            for kept in shorter.keptRanges(for: entry.sourceId) where kept.upperBound > cursor {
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
                ripple(&project, at..<at, length)
            } else {
                ripple(&project, gap)
            }
        }
    }
}
