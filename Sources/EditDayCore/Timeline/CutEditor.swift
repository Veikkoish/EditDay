import Foundation

/// Manual word-level edits of a cut list. Pure and deterministic.
///
/// A word is *kept* when its midpoint lies in a kept range (the rule `TimelineMap` and `TimelineBuilder` use).
/// Punctuation-only words are ignored when looking for neighbours.
///
/// - `removeWords`: removes the source range from `prev.end + keepAfter` to `next.start − keepBefore` (the
///   Roughcut join: `keepGap` split in the `padAfter`:`padBefore` ratio), where prev/next are the nearest kept
///   words outside the range; the removal always covers `[first.start, last.end]`. With no kept word before
///   (after), everything of that source before (after) the range goes, like Roughcut's head (tail).
///   Cuts are split in place; the first piece keeps the id, later pieces get fresh `cN` ids.
/// - `restoreWords`: re-inserts `[first.start − padBefore, last.end + padAfter]`, stretched to touch a kept
///   neighbouring word when the gap to it is at most `keepGap` (longer silences stay removed), and clamped so it never reaches into a removed neighbouring word. Cuts it overlaps or
///   touches (within `mergeTolerance`) merge into the first of them (array order); otherwise a new cut is
///   inserted after the last cut of that source that ends before it.
/// Cuts of other sources are never touched. Pass `TimelineBuilder.effectiveCuts(project)` so an uncut project
/// starts from the whole source.
public enum CutEditor {
    public static let mergeTolerance = 0.05
    static let sliver = 0.01

    /// Kept flag per word (midpoint rule).
    public static func keptMask(words: [Word], cuts: [Cut], sourceId: String) -> [Bool] {
        let map = TimelineMap(cuts: cuts)
        return words.map { map.entryIndex(forSource: $0.source ?? sourceId, time: ($0.start + $0.end) / 2) != nil }
    }

    /// Out-of-range indices return `cuts` unchanged.
    public static func removeWords(_ range: ClosedRange<Int>, words: [Word], cuts: [Cut], sourceId: String,
                                   options: RoughcutOptions = .default) -> [Cut] {
        guard range.lowerBound >= 0, range.upperBound < words.count else { return cuts }
        let r = range
        let kept = keptMask(words: words, cuts: cuts, sourceId: sourceId)
        let padSum = options.padAfter + options.padBefore
        let keepAfter = padSum > 0 ? options.keepGap * options.padAfter / padSum : options.keepGap / 2
        let keepBefore = options.keepGap - keepAfter
        if words.contains(where: { $0.source != nil }) {
            return removeAnchoredWords(r, words: words, cuts: cuts, sourceId: sourceId, keepAfter: keepAfter, keepBefore: keepBefore)
        }
        let first = words[r.lowerBound], last = words[r.upperBound]
        let prev = (0..<r.lowerBound).last { kept[$0] && !TimelineBuilder.isPunctuationOnly(words[$0].text) }
        let next = (r.upperBound + 1..<words.count).first { kept[$0] && !TimelineBuilder.isPunctuationOnly(words[$0].text) }
        let start = prev.map { min(words[$0].end + keepAfter, first.start) } ?? -Double.infinity
        let end = next.map { max(words[$0].start - keepBefore, last.end) } ?? Double.infinity
        return subtract(start...end, from: cuts, sourceId: sourceId)
    }

    public static func restoreWords(_ range: ClosedRange<Int>, words: [Word], cuts: [Cut], sourceId: String,
                                    sourceDuration: Double? = nil, durations: [String: Double] = [:],
                                    options: RoughcutOptions = .default) -> [Cut] {
        guard range.lowerBound >= 0, range.upperBound < words.count else { return cuts }
        if words.contains(where: { $0.source != nil }) {
            return restoreAnchoredWords(range, words: words, cuts: cuts, sourceId: sourceId, durations: durations, options: options)
        }
        let r = range
        let kept = keptMask(words: words, cuts: cuts, sourceId: sourceId)
        var start = max(0, words[r.lowerBound].start - options.padBefore)
        var end = words[r.upperBound].end + options.padAfter
        if let d = sourceDuration, d > 0 { end = min(end, d) }
        if r.lowerBound > 0 {
            let p = words[r.lowerBound - 1]
            if !kept[r.lowerBound - 1] {
                start = max(start, p.end)
            } else if words[r.lowerBound].start - p.end <= options.keepGap {
                start = min(start, p.end)
            }
        }
        if r.upperBound + 1 < words.count {
            let n = words[r.upperBound + 1]
            if !kept[r.upperBound + 1] {
                end = min(end, n.start)
            } else if n.start - words[r.upperBound].end <= options.keepGap {
                end = max(end, n.start)
            }
        }
        guard end - start > sliver else { return cuts }
        return insert(start...end, into: cuts, sourceId: sourceId)
    }

    /// Removes an output interval across cuts while preserving source order and unique cut ids.
    public static func removeOutputRange(_ range: ClosedRange<Double>, cuts: [Cut]) -> [Cut] {
        guard range.lowerBound.isFinite, range.upperBound.isFinite, range.lowerBound >= 0,
              range.upperBound > range.lowerBound else { return cuts }
        var result: [Cut] = []
        var ids = Set(cuts.map(\.id))
        var cursor = 0.0
        for cut in cuts {
            let duration = max(0, cut.out - cut.in)
            defer { cursor += duration }
            let start = max(cursor, range.lowerBound), end = min(cursor + duration, range.upperBound)
            guard end > start else { result.append(cut); continue }
            var pieces: [Cut] = []
            if start - cursor > sliver {
                var left = cut; left.out = cut.in + start - cursor; pieces.append(left)
            }
            if cursor + duration - end > sliver {
                var right = cut; right.in = cut.in + end - cursor; pieces.append(right)
            }
            for (index, var piece) in pieces.enumerated() {
                if index > 0 { piece.id = freshId(&ids) }
                result.append(piece)
            }
        }
        return result
    }

    // MARK: - Range operations

    /// Removes `range` (source time) from every cut of `sourceId`, splitting cuts in place.
    static func subtract(_ range: ClosedRange<Double>, from cuts: [Cut], sourceId: String) -> [Cut] {
        var ids = Set(cuts.map(\.id))
        var out: [Cut] = []
        for cut in cuts {
            guard cut.source == sourceId, range.lowerBound < cut.out, range.upperBound > cut.in else {
                out.append(cut); continue
            }
            var pieces: [Cut] = []
            if range.lowerBound - cut.in > sliver {
                var left = cut; left.out = range.lowerBound; pieces.append(left)
            }
            if cut.out - range.upperBound > sliver {
                var right = cut; right.in = range.upperBound; pieces.append(right)
            }
            for (i, var piece) in pieces.enumerated() {
                if i > 0 { piece.id = freshId(&ids) }
                out.append(piece)
            }
        }
        return out
    }

    /// Adds `range` (source time) for `sourceId`, merging with cuts it overlaps or touches.
    static func insert(_ range: ClosedRange<Double>, into cuts: [Cut], sourceId: String) -> [Cut] {
        var out = cuts
        var cursor = range.lowerBound
        for kept in TimelineMap(cuts: cuts).keptRanges(for: sourceId) where kept.upperBound > cursor {
            if cursor < kept.lowerBound {
                fill(cursor...min(range.upperBound, kept.lowerBound), into: &out, sourceId: sourceId)
            }
            cursor = max(cursor, kept.upperBound)
            if cursor >= range.upperBound { return out }
        }
        if cursor < range.upperBound { fill(cursor...range.upperBound, into: &out, sourceId: sourceId) }
        return out
    }

    /// Only the immediate neighbours of a missing interval can be joined.
    private static func fill(_ range: ClosedRange<Double>, into out: inout [Cut], sourceId: String) {
        let cuts = out
        let left = cuts.indices.filter {
            cuts[$0].source == sourceId && cuts[$0].out <= range.lowerBound
                && cuts[$0].out >= range.lowerBound - mergeTolerance
        }.max { cuts[$0].out < cuts[$1].out }
        let right = cuts.indices.filter {
            cuts[$0].source == sourceId && cuts[$0].in >= range.upperBound
                && cuts[$0].in <= range.upperBound + mergeTolerance
        }.min { cuts[$0].in < cuts[$1].in }
        if let left {
            out[left].out = range.upperBound
            if let right, right == left + 1, cuts[left].crop == cuts[right].crop,
               cuts[left].extras == cuts[right].extras, cuts[left].videoGrade ?? true == cuts[right].videoGrade ?? true {
                out[left].out = cuts[right].out
                out.remove(at: right)
            }
            return
        }
        if let right {
            out[right].in = range.lowerBound
            return
        }
        var ids = Set(cuts.map(\.id))
        let template = cuts.first { $0.source == sourceId }
        var cut = Cut(id: freshId(&ids), source: sourceId, in: range.lowerBound, out: range.upperBound, crop: template?.crop)
        cut.videoGrade = template?.videoGrade
        let after = cuts.indices.last { cuts[$0].source == sourceId && cuts[$0].out <= range.lowerBound }
        let before = cuts.indices.first { cuts[$0].source == sourceId }
        let position = after.map { $0 + 1 } ?? before ?? cuts.count
        out.insert(cut, at: position)
    }

    /// The next unused `cN` id.
    static func freshId(_ ids: inout Set<String>) -> String {
        var n = ids.count + 1
        while ids.contains("c\(n)") { n += 1 }
        ids.insert("c\(n)")
        return "c\(n)"
    }
}
