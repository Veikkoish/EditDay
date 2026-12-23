import Foundation

/// Plans a light rough cut from word timings + detected silences. Pure and deterministic.
///
/// Rules (PLAN §1 "light cutting"):
/// - **Head/tail**: remove before the first kept word − `padBefore` and after the last + `padAfter`.
/// - **Gaps**: a gap between consecutive kept words that is ≤ `maxGap` is never touched. A longer gap
///   is removable when word timing says so (gap > `maxGap`) AND the detected silences cover
///   ≥ `silenceCoverage` (60 %) of it — otherwise the gap probably holds untranscribed sound (a laugh, a
///   breath-y word) and is kept. `silences == nil` (detector not run): word timing alone decides. A
///   detector that returned zero silences although the words have long gaps is not trusted: word timing
///   decides and the result reports `silenceDetectorUnreliable`.
///   A removable gap shrinks to `keepGap` (`padAfter` after the previous word + `padBefore` before the
///   next, scaled to sum to `keepGap`); removals shorter than `minCut` are skipped.
/// - **Retakes**: see `RetakeDetector`. The gap around a dropped attempt is removed like a long gap
///   (no `maxGap` / `minCut` threshold), keeping up to `keepGap` of pause at the join — but the removal
///   always spans the whole dropped attempt (from its first word's start to its last word's end), so no
///   fragment of it survives the join.
/// - **Edges**: word times can be a little off, so where the silences show that speech starts earlier or runs on longer
///   (by up to `edgeReach`), the cut follows the sound. A word timed well inside a silence starts (or ends) `quietMargin` from the sound instead.
/// - Kept ranges closer than 0.05 s merge; cuts are "c1", "c2", … in source order.
public enum Roughcut {
    static let mergeTolerance = 0.05
    static let edgeReach = 0.4
    /// Quiet first and last sounds can measure as silence.
    static let quietMargin = 0.1

    public static func plan(words: [Word], silences: [ClosedRange<Double>]?, sourceId: String,
                            sourceDuration: Double, options: RoughcutOptions = .default) -> RoughcutResult {
        let retakes = RetakeDetector.detect(words, options: options)
        var dropped = Set<Int>()
        for r in retakes { dropped.formUnion(r.droppedWords) }
        let kept = words.indices.filter { !dropped.contains($0) && !TimelineBuilder.isPunctuationOnly(words[$0].text) }
        let duration = max(sourceDuration, 0)
        guard let firstIdx = kept.first, let lastIdx = kept.last, duration > 0 else {
            let removed = duration > 0 ? [Removal(start: 0, end: duration, reason: .head)] : []
            return RoughcutResult(cuts: [], removed: removed, keptDuration: 0, removedDuration: duration, retakes: retakes,
                                  silenceDetectorUnreliable: false)
        }

        var removals: [Removal] = []
        let heard = (silences ?? []).sorted { $0.lowerBound < $1.lowerBound }
        func start(_ i: Int) -> Double {
            speechStart(words[i].start, after: i > 0 ? words[i - 1].end : 0,
                        before: i + 1 < words.count ? words[i + 1].start : words[i].end, silences: heard)
        }
        func end(_ i: Int) -> Double {
            speechEnd(words[i].end, after: words[i].start, before: i + 1 < words.count ? words[i + 1].start : duration, silences: heard)
        }
        var headEnd = min(duration, max(0, start(firstIdx) - options.padBefore))
        // A dropped attempt before the first kept word must not leak in through the pad.
        if let lastDropped = (0..<firstIdx).last(where: { dropped.contains($0) }) {
            headEnd = min(max(headEnd, end(lastDropped)), start(firstIdx))
        }
        if headEnd > mergeTolerance { removals.append(.init(start: 0, end: headEnd, reason: .head)) }

        let padSum = options.padAfter + options.padBefore
        let keepAfter = padSum > 0 ? options.keepGap * options.padAfter / padSum : options.keepGap / 2
        let keepBefore = options.keepGap - keepAfter
        let hasLongGap = zip(kept, kept.dropFirst()).contains { a, b in
            !(a + 1..<b).contains { dropped.contains($0) } && words[b].start - words[a].end > options.maxGap
        }
        let unreliable = silences?.isEmpty == true && hasLongGap
        // nil = word timing decides (detector not run, or not trusted).
        let sortedSilences = unreliable ? nil : silences?.sorted { $0.lowerBound < $1.lowerBound }

        for (a, b) in zip(kept, kept.dropFirst()) {
            let aEnd = words[a].end, bStart = words[b].start
            let gap = bStart - aEnd
            let between = b > a + 1 ? (a + 1..<b).filter { dropped.contains($0) } : []
            if let firstDropped = between.first, let lastDropped = between.last {
                let aEnd = end(a), bStart = start(b), gap = bStart - aEnd
                let scale = gap < options.keepGap ? max(gap, 0) / options.keepGap : 1
                // Where word times overlap, the kept word wins.
                let s = max(min(aEnd + keepAfter * scale, start(firstDropped)), words[a].end)
                let e = max(bStart - keepBefore * scale, min(end(lastDropped), words[b].start))
                if e - s > mergeTolerance { removals.append(.init(start: s, end: e, reason: .retake)) }
            } else if gap > options.maxGap,
                      sortedSilences.map({ coverage(aEnd...bStart, by: $0) >= options.silenceCoverage }) ?? true {
                let s = end(a) + keepAfter, e = start(b) - keepBefore
                if e - s >= options.minCut { removals.append(.init(start: s, end: e, reason: .silence)) }
            }
        }

        let tailStart = max(0, end(lastIdx) + options.padAfter)
        if duration - tailStart > mergeTolerance { removals.append(.init(start: tailStart, end: duration, reason: .tail)) }

        removals = removals.map { r in
            var r = r; r.start = max(0, r.start); r.end = min(duration, r.end); return r
        }.filter { $0.end > $0.start }.sorted { $0.start < $1.start }

        let keptRanges = complement(of: removals, in: duration)
        let cuts = keptRanges.enumerated().map { i, r in
            Cut(id: "c\(i + 1)", source: sourceId, in: r.lowerBound, out: r.upperBound)
        }
        let keptDuration = keptRanges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
        return RoughcutResult(cuts: cuts, removed: removals, keptDuration: keptDuration,
                              removedDuration: duration - keptDuration, retakes: retakes,
                              silenceDetectorUnreliable: unreliable)
    }

    /// Where the sound before a word begins: the end of the last silence before it, when that is close.
    static func speechStart(_ start: Double, after previous: Double, before next: Double, silences: [ClosedRange<Double>]) -> Double {
        guard let silence = silences.last(where: { $0.lowerBound < start }) else { return start }
        if silence.upperBound >= start { return silence.upperBound < next ? max(start, silence.upperBound - quietMargin) : start }
        return silence.upperBound > max(previous, start - edgeReach) ? silence.upperBound : start
    }

    /// Where the sound after a word stops: the start of the next silence, when that is close.
    static func speechEnd(_ end: Double, after start: Double, before next: Double, silences: [ClosedRange<Double>]) -> Double {
        guard let silence = silences.first(where: { $0.upperBound > end }) else { return end }
        if silence.lowerBound <= end { return silence.lowerBound > start ? min(end, silence.lowerBound + quietMargin) : end }
        return silence.lowerBound < min(next, end + edgeReach) ? silence.lowerBound : end
    }

    /// Fraction of `range` covered by the (sorted, possibly overlapping) silences.
    static func coverage(_ range: ClosedRange<Double>, by silences: [ClosedRange<Double>]) -> Double {
        let len = range.upperBound - range.lowerBound
        guard len > 0 else { return 0 }
        var covered = 0.0
        var cursor = range.lowerBound
        for s in silences where s.upperBound > cursor && s.lowerBound < range.upperBound {
            let lo = max(cursor, s.lowerBound), hi = min(range.upperBound, s.upperBound)
            if hi > lo { covered += hi - lo; cursor = hi }
        }
        return covered / len
    }

    /// [0, duration] minus the removals; kept pieces closer than `mergeTolerance` merge, slivers drop.
    static func complement(of removals: [Removal], in duration: Double) -> [ClosedRange<Double>] {
        var kept: [ClosedRange<Double>] = []
        var cursor = 0.0
        for r in removals {
            if r.start > cursor { kept.append(cursor...r.start) }
            cursor = max(cursor, r.end)
        }
        if duration > cursor { kept.append(cursor...duration) }
        var merged: [ClosedRange<Double>] = []
        for r in kept {
            if let last = merged.last, r.lowerBound - last.upperBound < mergeTolerance {
                merged[merged.count - 1] = last.lowerBound...r.upperBound
            } else {
                merged.append(r)
            }
        }
        return merged.filter { $0.upperBound - $0.lowerBound > 0.01 }
    }
}
