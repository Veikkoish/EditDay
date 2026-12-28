import Foundation

/// What happens to everything later when a clip on V1 is deleted or trimmed.
public enum PrecisionRipple: Equatable, Sendable {
    /// Deleting closes the gap, trimming leaves one. Music that would run into the music before it stays.
    case standard
    /// Both close the gap (or make room), and everything that starts later moves by the same amount on every track.
    /// Sound that is already playing there runs on: moving it would lose its beginning.
    case everything
}

extension PrecisionPicture {
    /// Trims clip `i` so that the clip after it stays attached: it keeps its place, only its length changes.
    static func trimRippling(_ i: Int, _ edge: PrecisionEdge, to proposed: Double, cuts: inout [Cut], map: TimelineMap,
                             sourceDuration: Double, minimum: Double, project: inout Project) throws {
        let entry = map.entries[i], start = entry.outputStart, end = entry.outputEnd, before = project
        let at: Double, change: Double
        if edge == .start {
            let new = max(start - entry.roomBefore, min(proposed, end - minimum))
            cuts[i].in = entry.pace.source(from: entry.sourceIn, after: new - start)
            (at, change) = (start, start - new)
        } else {
            let new = min(end + entry.roomAfter(sourceDuration), max(proposed, start + minimum))
            cuts[i].out = entry.pace.source(from: entry.sourceIn, after: new - start)
            (at, change) = (min(end, new), new - end)
        }
        guard abs(change) > 1e-9, entry.pace.length(from: cuts[i].in, to: cuts[i].out) >= minimum - 1e-9 else {
            throw Failure("Picture edge is already at its limit.")
        }
        cuts[i].settleStill()
        if cuts.contains(where: { $0.outputStart != nil }) {
            for n in cuts.indices { cuts[n].outputStart = map.entries[n].outputStart + (n > i ? change : 0) }
        }
        project.cuts = cuts
        if change < 0 { ripple(&project, at..<(at - change), strict: true) } else {
            ripple(&project, at..<at, change, restoring: true, strict: true)
        }
        ExtractedSound.follow(&project, from: before)
        cuts = project.cuts
    }
}
