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
        let entries = Dictionary(TimelineMap(cuts: cuts).entries.map { ($0.cutID, $0) }, uniquingKeysWith: { a, _ in a })
        for cut in cuts {
            guard let entry = entries[cut.id], range.lowerBound < entry.outputEnd, range.upperBound > entry.outputStart else {
                result.append(cut); continue
            }
            var pieces: [Cut] = []
            if range.lowerBound - entry.outputStart > sliver {
                var left = cut; left.out = entry.cutTime(atOutput: range.lowerBound); pieces.append(left)
            }
            if entry.outputEnd - range.upperBound > sliver {
                var right = cut; right.in = entry.cutTime(atOutput: range.upperBound); pieces.append(right)
            }
            for (index, piece) in pieces.enumerated() {
                var piece = piece.piece(first: index == 0, last: index == pieces.count - 1)
                if index > 0 { piece.id = freshId(&ids) }
                result.append(piece)
            }
        }
        return result
    }

    /// After words were cut or restored: clips with fixed places move up or down with their footage, and every gap
    /// between clips keeps its length. Timelines where clips just follow each other stay that way.
    static func keepingGaps(_ cuts: [Cut], from before: [Cut]) -> [Cut] {
        guard (cuts + before).contains(where: { $0.outputStart != nil }) else { return cuts }
        let old = TimelineMap(cuts: before).entries, ids = Set(cuts.map(\.id))
        let gaps = old.indices.map { old[$0].outputStart - ($0 > 0 ? old[$0 - 1].outputEnd : 0) }
        var out = cuts, cursor = 0.0, seen = -1
        for i in out.indices where out[i].out > out[i].in {
            func shares(_ e: TimelineMap.Entry) -> Bool {
                e.isFrozen == (out[i].freeze != nil) && e.sourceId == out[i].source && e.sourceIn < out[i].out && out[i].in < e.sourceOut
            }
            let origin = old.firstIndex { $0.cutID == out[i].id && shares($0) }
                ?? old.indices.first { $0 >= max(seen, 0) && shares(old[$0]) }
            if let origin, origin > seen {
                cursor += gaps[(seen + 1)...origin].reduce(0, +)
                seen = origin
                // Clips that were joined into this one.
                while seen + 1 < old.count, shares(old[seen + 1]), !ids.contains(old[seen + 1].cutID) { seen += 1 }
            }
            out[i].outputStart = cursor
            cursor += out[i].pace.length(from: out[i].in, to: out[i].out)
        }
        return out
    }

    // MARK: - Range operations

    /// Removes `range` (source time) from every cut of `sourceId`, splitting cuts in place.
    static func subtract(_ range: ClosedRange<Double>, from cuts: [Cut], sourceId: String) -> [Cut] {
        var ids = Set(cuts.map(\.id))
        var out: [Cut] = []
        for cut in cuts {
            guard cut.source == sourceId, cut.freeze == nil, range.lowerBound < cut.out, range.upperBound > cut.in else {
                out.append(cut); continue
            }
            var pieces: [Cut] = []
            if range.lowerBound - cut.in > sliver {
                var left = cut; left.out = range.lowerBound; pieces.append(left)
            }
            if cut.out - range.upperBound > sliver {
                var right = cut; right.in = range.upperBound; pieces.append(right)
            }
            for (i, piece) in pieces.enumerated() {
                var piece = piece.piece(first: i == 0, last: i == pieces.count - 1)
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
        let cuts = out, mine = cuts.indices.filter { cuts[$0].source == sourceId && cuts[$0].freeze == nil }
        let left = mine.filter { cuts[$0].out <= range.lowerBound && cuts[$0].out >= range.lowerBound - mergeTolerance }
            .max { cuts[$0].out < cuts[$1].out }.flatMap { holdsAfter($0, cuts, upTo: range.lowerBound) ? nil : $0 }
        let right = mine.filter { cuts[$0].in >= range.upperBound && cuts[$0].in <= range.upperBound + mergeTolerance }
            .min { cuts[$0].in < cuts[$1].in }.flatMap { holdsBefore($0, cuts, from: range.upperBound) ? nil : $0 }
        if let left {
            out[left].out = range.upperBound
            if let right, right == left + 1, cuts[left].continues(into: cuts[right]) {
                out[left].append(cuts[right])
                out.remove(at: right)
            }
            return
        }
        if let right {
            out[right].in = range.lowerBound
            return
        }
        var ids = Set(cuts.map(\.id))
        let footage = mine.map { cuts[$0] }
        let earlier = footage.filter { $0.out <= range.lowerBound }.max { $0.out < $1.out }
        let later = footage.filter { $0.in >= range.upperBound }.min { $0.in < $1.in }
        var cut = Cut(id: "", source: sourceId, in: range.lowerBound, out: range.upperBound)
        if let earlier, let later, earlier.continues(into: later) {
            // From the middle of what was one clip: it looks and plays like the rest of it.
            cut = earlier.piece(first: false, last: false)
            (cut.in, cut.out, cut.outputStart) = (range.lowerBound, range.upperBound, nil)
        } else {
            let near = [earlier, later].compactMap { $0 }.min { a, b in
                max(range.lowerBound - a.out, a.in - range.upperBound) < max(range.lowerBound - b.out, b.in - range.upperBound)
            }
            cut.takeLook(of: near)
            cut.adjust = near?.adjust
        }
        cut.id = freshId(&ids)
        let after = mine.last { cuts[$0].out <= range.lowerBound }
        let before = cuts.indices.first { cuts[$0].source == sourceId }
        var position = after.map { $0 + 1 } ?? before ?? cuts.count
        if let after { position = pastStills(after, cuts, upTo: range.lowerBound) }
        out.insert(cut, at: position)
    }

    /// The clip's own picture stands still right after it, so footage that comes back goes after the still.
    static func holdsAfter(_ i: Int, _ cuts: [Cut], upTo time: Double) -> Bool {
        pastStills(i, cuts, upTo: time) > i + 1
    }

    /// The place after clip `i` and the stills of its picture up to `time`.
    static func pastStills(_ i: Int, _ cuts: [Cut], upTo time: Double) -> Int {
        i + 1 + cuts[(i + 1)...].prefix { $0.source == cuts[i].source && $0.freeze.map { $0 <= time + 1e-6 } ?? false }.count
    }

    /// The same right before it, for footage that comes back before the still.
    static func holdsBefore(_ i: Int, _ cuts: [Cut], from time: Double) -> Bool {
        i > 0 && cuts[i - 1].source == cuts[i].source && cuts[i - 1].freeze.map { $0 >= time - 1e-6 } ?? false
    }

    /// The next unused `cN` id.
    static func freshId(_ ids: inout Set<String>) -> String {
        var n = ids.count + 1
        while ids.contains("c\(n)") { n += 1 }
        ids.insert("c\(n)")
        return "c\(n)"
    }
}
