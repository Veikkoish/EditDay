import Foundation

/// Turns a drag of a cut block's edge into one word-range edit for `CutEditor`. Pure.
public enum CutEdgeDrag {
    public enum Edge: Sendable, Equatable { case leading, trailing }
    public enum Change: Sendable, Equatable { case remove(ClosedRange<Int>), restore(ClosedRange<Int>) }

    /// `delta` is signed source seconds: positive moves the edge later, for both edges. So a trailing edge
    /// restores with delta > 0 and a leading edge restores with delta < 0. A word counts once the edge passes
    /// its midpoint. Nil when no word is affected.
    public static func propose(entry: Int, edge: Edge, delta: Double, map: TimelineMap, words: [Word],
                               kept: [Bool], sourceId: String) -> Change? {
        guard !words.contains(where: { $0.source != nil }), map.entries.indices.contains(entry), kept.count == words.count, delta.isFinite, delta != 0 else { return nil }
        let e = map.entries[entry]
        guard e.sourceId == sourceId else { return nil }
        func mid(_ i: Int) -> Double { (words[i].start + words[i].end) / 2 }

        let affected: [Int]
        let restoring: Bool
        switch edge {
        case .trailing:
            let target = e.sourceOut + delta
            restoring = delta > 0
            if restoring {
                let following = words.indices.filter { mid($0) > e.sourceOut }
                affected = Array(following.prefix { !kept[$0] && mid($0) <= target })
            } else {
                affected = words.indices.filter {
                    kept[$0] && mid($0) >= e.sourceIn && mid($0) <= e.sourceOut && mid($0) > target
                }
            }
        case .leading:
            let target = e.sourceIn + delta
            restoring = delta < 0
            if restoring {
                let preceding = words.indices.filter { mid($0) < e.sourceIn }.reversed()
                affected = preceding.prefix { !kept[$0] && mid($0) >= target }.reversed()
            } else {
                affected = words.indices.filter {
                    kept[$0] && mid($0) >= e.sourceIn && mid($0) <= e.sourceOut && mid($0) < target
                }
            }
        }
        guard let lo = affected.min(), let hi = affected.max(),
              affected.contains(where: { !TimelineBuilder.isPunctuationOnly(words[$0].text) }) else { return nil }
        return restoring ? .restore(lo...hi) : .remove(lo...hi)
    }
}
