import Foundation

/// Turns a drag of a cutaway block (output seconds) into word anchors. Pure.
public enum CutawayDrag {
    public enum Handle: Sendable, Equatable { case body, start, end }

    public struct Proposal: Sendable, Equatable {
        public var startWord: Int
        public var endWord: Int
        /// The output range the word anchors map to.
        public var output: ClosedRange<Double>
        /// Output delta of the start edge (start handle only); added to a video's `params.in`.
        public var assetInDelta: Double
        /// A neighbor or the minimum duration kept the edge from reaching the requested word.
        public var clamped: Bool

        public init(startWord: Int, endWord: Int, output: ClosedRange<Double>, assetInDelta: Double = 0,
                    clamped: Bool = false) {
            self.startWord = startWord; self.endWord = endWord; self.output = output
            self.assetInDelta = assetInDelta; self.clamped = clamped
        }
    }

    static let epsilon = 1e-9

    /// - Parameters:
    ///   - original: the cutaway's output range when the drag started.
    ///   - before: output end of the previous cutaway, if any.
    ///   - after: output start of the next cutaway, if any.
    ///   - snapTargets: output times; pass `[]` to disable snapping (⌥).
    ///   - snapTolerance: seconds (the view converts its pixel tolerance).
    /// A cutaway that already overlaps a neighbor is not pushed out; it just cannot overlap further.
    public static func propose(handle: Handle, original: ClosedRange<Double>, delta: Double, grid: WordGrid,
                               before: Double?, after: Double?, snapTargets: [Double], snapTolerance: Double,
                               minDuration: Double = TimelineBuilder.minCutawayDuration) -> Proposal? {
        guard delta.isFinite, !grid.kept.isEmpty else { return nil }
        let lower = before.map { min($0, original.lowerBound) } ?? -.infinity
        let upper = after.map { max($0, original.upperBound) } ?? .infinity
        func snap(_ t: Double) -> Double { TimelineSnap.snap(t, to: snapTargets, tolerance: snapTolerance) }

        switch handle {
        case .start:
            let t = snap(original.lowerBound + delta)
            guard let fixed = grid.nearestEnd(to: original.upperBound), let free = grid.nearestStart(to: t) else { return nil }
            let ranked = grid.kept.sorted { abs($0.outputStart - t) < abs($1.outputStart - t) }
            for w in ranked {
                guard let r = grid.outputRange(startWord: w.index, endWord: fixed.index),
                      r.lowerBound >= lower - epsilon, longEnough(r, minDuration) else { continue }
                return Proposal(startWord: w.index, endWord: fixed.index, output: r,
                                assetInDelta: r.lowerBound - original.lowerBound, clamped: w.index != free.index)
            }
            return nil
        case .end:
            let t = snap(original.upperBound + delta)
            guard let fixed = grid.nearestStart(to: original.lowerBound), let free = grid.nearestEnd(to: t) else { return nil }
            let ranked = grid.kept.sorted { abs($0.outputEnd - t) < abs($1.outputEnd - t) }
            for w in ranked {
                guard let r = grid.outputRange(startWord: fixed.index, endWord: w.index),
                      r.upperBound <= upper + epsilon, longEnough(r, minDuration) else { continue }
                return Proposal(startWord: fixed.index, endWord: w.index, output: r, clamped: w.index != free.index)
            }
            return nil
        case .body:
            return proposeMove(original: original, delta: delta, grid: grid, lower: lower, upper: upper,
                               snapTargets: snapTargets, snapTolerance: snapTolerance, minDuration: minDuration)
        }
    }

    static func proposeMove(original: ClosedRange<Double>, delta: Double, grid: WordGrid, lower: Double, upper: Double,
                            snapTargets: [Double], snapTolerance: Double, minDuration: Double) -> Proposal? {
        // Snap whichever edge needs the smaller adjustment; both edges move by it.
        var d = delta
        let offsets = [original.lowerBound + delta, original.upperBound + delta].compactMap { raw -> Double? in
            let s = TimelineSnap.snap(raw, to: snapTargets, tolerance: snapTolerance)
            return s == raw ? nil : s - raw
        }
        if let best = offsets.min(by: { abs($0) < abs($1) }) { d += best }
        guard let freeStart = grid.nearestStart(to: original.lowerBound + d),
              let freeEnd = grid.nearestEnd(to: original.upperBound + d) else { return nil }
        let clampedDelta = min(max(d, lower - original.lowerBound), upper - original.upperBound)
        let ts = original.lowerBound + clampedDelta, te = original.upperBound + clampedDelta

        let starts = grid.kept.filter { $0.outputStart >= lower - epsilon }
            .sorted { abs($0.outputStart - ts) < abs($1.outputStart - ts) }
        let ends = grid.kept.filter { $0.outputEnd <= upper + epsilon }
            .sorted { abs($0.outputEnd - te) < abs($1.outputEnd - te) }
        func best(_ starts: ArraySlice<KeptWord>, _ ends: ArraySlice<KeptWord>) -> Proposal? {
            var found: (cost: Double, proposal: Proposal)?
            for s in starts {
                for e in ends {
                    guard let r = grid.outputRange(startWord: s.index, endWord: e.index),
                          r.lowerBound >= lower - epsilon, r.upperBound <= upper + epsilon,
                          longEnough(r, minDuration) else { continue }
                    let cost = abs(r.lowerBound - ts) + abs(r.upperBound - te)
                    if let f = found, f.cost <= cost { continue }
                    found = (cost, Proposal(startWord: s.index, endWord: e.index, output: r,
                                            clamped: s.index != freeStart.index || e.index != freeEnd.index))
                }
            }
            return found?.proposal
        }
        // The nearest few words almost always contain the answer; widen (bounded, this runs per mouse move) only if they do not.
        return best(starts.prefix(24), ends.prefix(24)) ?? best(starts.prefix(200), ends.prefix(200))
    }

    static func longEnough(_ r: ClosedRange<Double>, _ minDuration: Double) -> Bool {
        r.upperBound - r.lowerBound >= minDuration - epsilon
    }

    /// The cutaway with `.word` anchors from the proposal. A video's `params.in` moves by `assetInDelta` (≥ 0).
    public static func apply(_ p: Proposal, to c: Cutaway) -> Cutaway {
        var out = c
        out.start = .word(p.startWord)
        out.end = .word(p.endWord)
        guard c.kind.rawValue == "video", abs(p.assetInDelta) > epsilon else { return out }
        var params: [String: JSONValue]
        switch c.params {
        case nil: params = [:]
        case .object(let o): params = o
        default: return out
        }
        params["in"] = .number(max(0, (params["in"]?.doubleValue ?? 0) + p.assetInDelta))
        out.params = .object(params)
        return out
    }
}
