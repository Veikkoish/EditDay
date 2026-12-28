import Foundation

/// Which clips are shown closer, so that jump cuts look meant.
public struct PunchPlan: Sendable, Equatable {
    /// Clips to show closer.
    public var closer: [String] = []
    /// Clips to show as recorded.
    public var wide: [String] = []
    /// Would be closer, but have a zoom of their own.
    public var zoomed: [String] = []
}

/// A jump cut on V1: the recording goes on after a part was removed.
public struct JumpCut: Sendable, Equatable {
    /// The clip after the cut.
    public var id: String
    public var time: Double
    /// Both sides are equally close, so the jump shows.
    public var isBare: Bool
}

public extension RenderTimeline {
    private enum Meeting { case other, same, jump }

    /// How each clip follows the one before it. A split alone, or a transition, needs no change of size.
    private var meetings: [(segment: Segment, meets: Meeting)] {
        joins.map { join in
            let segment = segments[join.index]
            guard join.isJoin, join.index > 0, segments[join.index - 1].sourceId == segment.sourceId else { return (segment, .other) }
            let before = segments[join.index - 1]
            // Into and out of a still the picture may be a frame or two apart.
            let slack = before.freeze ?? segment.freeze == nil ? 1e-3 : 0.1
            let runsOn = abs((before.freeze ?? before.sourceOut) - (segment.freeze ?? segment.sourceIn)) < slack
            return (segment, runsOn || join.isDrawn ? .same : .jump)
        }
    }

    /// Every other jump cut of the same recording goes closer, the ones between go back. Another recording starts as recorded.
    /// `ids` nil = all clips; the others stay as they are and are taken into account. `cannot`: clips with too few pixels.
    func alternatingPunchIns(_ ids: Set<String>? = nil, cannot: Set<String> = []) -> PunchPlan {
        var plan = PunchPlan(), closer = false
        for (segment, meets) in meetings {
            let id = segment.cutID ?? "", own = segment.zoomKeyframes?.isEmpty == false
            guard ids?.contains(id) ?? true else { closer = segment.punchIn != nil; continue }
            closer = meets == .jump ? !closer : meets == .same && closer
            if closer, own { plan.zoomed.append(id) }
            if own || cannot.contains(id) { closer = false }
            if closer { plan.closer.append(id) } else { plan.wide.append(id) }
        }
        return plan
    }

    var jumpCuts: [JumpCut] {
        let all = meetings
        return all.indices.dropFirst().filter { all[$0].meets == .jump }.map { i in
            let (a, b) = (all[i - 1].segment, all[i].segment)
            let zoomed = [a, b].contains { $0.zoomKeyframes?.isEmpty == false }
            return JumpCut(id: b.cutID ?? "", time: b.outputStart, isBare: !zoomed && a.punchIn?.scale == b.punchIn?.scale)
        }
    }
}

public extension FaceTrack {
    /// Where the speaker's face mostly is in `range` of the file; nil when it is not seen there.
    func place(in range: ClosedRange<Double>, steady: SteadyPath? = nil) -> PicturePoint? {
        let seen = speaker.filter { range.contains($0.time) }.map { seen -> PicturePoint in
            let at = PicturePoint(x: seen.face.midX, y: seen.face.midY)
            return steady?.map(at: seen.time).apply(at) ?? at
        }
        guard !seen.isEmpty else { return nil }
        func middle(_ values: [Double]) -> Double { min(1, max(0, (values.sorted()[values.count / 2] * 1000).rounded() / 1000)) }
        return PicturePoint(x: middle(seen.map(\.x)), y: middle(seen.map(\.y)))
    }
}
