import Foundation

/// Ties words heard on the edited timeline back to the clip playing under them, so captions and word edits keep
/// following that clip when the timeline changes afterwards. Pure.
public enum TimelineTranscript {
    /// `words` are in output time. Words with no footage under their midpoint (nothing, or a freeze frame) cannot be anchored and
    /// are left out.
    public static func anchor(_ words: WordTranscript, map: TimelineMap) -> (transcript: WordTranscript, dropped: Int) {
        var out = words
        out.words = []
        for word in words.words {
            let middle = (word.start + word.end) / 2
            guard middle.isFinite, let entry = map.entries.first(where: { $0.outputStart <= middle && middle < $0.outputEnd }), !entry.isFrozen
            else { continue }
            var placed = word
            placed.source = entry.sourceId
            placed.start = entry.source(atOutput: max(word.start, entry.outputStart))
            placed.end = max(placed.start, entry.source(atOutput: min(word.end, entry.outputEnd)))
            // Words follow the first place their footage plays; a repeat of the same footage cannot be told apart.
            guard map.entryIndex(forSource: entry.sourceId, time: (placed.start + placed.end) / 2)
                    .map({ map.entries[$0].cutID == entry.cutID }) == true else { continue }
            out.words.append(placed)
        }
        let dropped = words.words.count - out.words.count
        // One clip played in order is an ordinary single-source transcript; keep that simpler form.
        let sources = Set(out.words.compactMap(\.source))
        out.source = sources.count == 1 ? sources.first : nil
        if sources.count == 1, zip(out.words, out.words.dropFirst()).allSatisfy({ $0.start <= $1.start }) {
            for i in out.words.indices { out.words[i].source = nil }
        }
        return (out, dropped)
    }
}

extension CutEditor {
    /// Longest silence restored between two removed words; more than this was a cut, not a pause.
    static let restoreGap = 1.0

    /// `removeWords` for a transcript whose words name their own source: only the cuts that hold the selected
    /// words change, whatever order the clips play in.
    static func removeAnchoredWords(_ range: ClosedRange<Int>, words: [Word], cuts: [Cut], sourceId: String,
                                    keepAfter: Double, keepBefore: Double) -> [Cut] {
        let map = TimelineMap(cuts: cuts)
        let homes = words.map { map.entryIndex(forSource: $0.source ?? sourceId, time: ($0.start + $0.end) / 2) }
        let entries = Dictionary(map.entries.enumerated().map { ($1.cutID, $0) }, uniquingKeysWith: { a, _ in a })
        let positioned = cuts.contains { $0.outputStart != nil }
        var ids = Set(cuts.map(\.id)), out: [Cut] = [], removed = 0.0
        for cut in cuts {
            guard let entry = entries[cut.id] else { out.append(cut); continue }
            let mine = words.indices.filter { homes[$0] == entry && !TimelineBuilder.isPunctuationOnly(words[$0].text) }
                .sorted { words[$0].start < words[$1].start }
            var keep: [ClosedRange<Double>] = [], cursor = cut.in, position = 0
            while position < mine.count {
                guard range.contains(mine[position]) else { position += 1; continue }
                var last = position
                while last + 1 < mine.count, range.contains(mine[last + 1]) { last += 1 }
                let start = position == 0 ? cut.in
                    : min(words[mine[position - 1]].end + keepAfter, words[mine[position]].start)
                let end = last + 1 == mine.count ? cut.out
                    : max(words[mine[last + 1]].start - keepBefore, words[mine[last]].end)
                if start - cursor > sliver { keep.append(cursor...start) }
                cursor = max(cursor, end)
                position = last + 1
            }
            if cut.out - cursor > sliver { keep.append(cursor...cut.out) }
            var at = map.entries[entry].outputStart - removed
            for (i, piece) in keep.enumerated() {
                var next = cut.piece(first: i == 0, last: i == keep.count - 1)
                next.in = piece.lowerBound; next.out = piece.upperBound
                if i > 0 { next.id = freshId(&ids) }
                if positioned { next.outputStart = at }
                at += next.pace.length(from: next.in, to: next.out)
                out.append(next)
            }
            removed += map.entries[entry].outputEnd - removed - at
        }
        return out
    }

    /// `restoreWords` for such a transcript: words return beside their neighbours in transcript order.
    static func restoreAnchoredWords(_ range: ClosedRange<Int>, words: [Word], cuts: [Cut], sourceId: String,
                                     durations: [String: Double], options: RoughcutOptions) -> [Cut] {
        func source(_ i: Int) -> String { words[i].source ?? sourceId }
        var runs: [ClosedRange<Int>] = []
        let kept = keptMask(words: words, cuts: cuts, sourceId: sourceId)
        for i in range where !kept[i] {
            if let last = runs.last, last.upperBound == i - 1, source(i - 1) == source(i),
               words[i].start >= words[i - 1].start, words[i].start - words[i - 1].end <= restoreGap {
                runs[runs.count - 1] = last.lowerBound...i
            } else { runs.append(i...i) }
        }
        var out = cuts
        for run in runs {
            let id = source(run.lowerBound)
            let map = TimelineMap(cuts: out)
            func home(_ i: Int) -> Int? {
                guard let e = map.entryIndex(forSource: source(i), time: (words[i].start + words[i].end) / 2) else { return nil }
                return out.firstIndex { $0.id == map.entries[e].cutID }
            }
            var low = max(0, words[run.lowerBound].start - options.padBefore)
            var high = words[run.upperBound].end + options.padAfter
            if let duration = durations[id], duration > 0 { high = min(high, duration) }
            if run.lowerBound > 0, source(run.lowerBound - 1) == id, words[run.lowerBound - 1].end <= words[run.lowerBound].start {
                low = max(low, words[run.lowerBound - 1].end)
            }
            if run.upperBound + 1 < words.count, source(run.upperBound + 1) == id,
               words[run.upperBound + 1].start >= words[run.upperBound].end {
                high = min(high, words[run.upperBound + 1].start)
            }
            let before = (0..<run.lowerBound).reversed().lazy.compactMap(home).first
            let after = (run.upperBound + 1..<words.count).lazy.compactMap(home).first
            let starts = map.entries.map(\.outputStart)
            let positioned = out.contains { $0.outputStart != nil } && starts.count == out.count
            if positioned { for i in out.indices { out[i].outputStart = starts[i] } }
            func shift(from index: Int, by seconds: Double) {
                guard positioned else { return }
                for i in out.indices where i >= index { out[i].outputStart = (out[i].outputStart ?? 0) + seconds }
            }
            // The silence left at a removal belongs to the join, so rejoin across up to `keepGap`.
            let reach = options.keepGap + mergeTolerance
            if let before, out[before].source == id, !holdsAfter(before, out, upTo: low), low - out[before].out <= reach,
               out[before].out <= words[run.lowerBound].end, high > out[before].out {
                var end = high
                let joins = before + 1 < out.count && out[before + 1].source == id && out[before + 1].freeze == nil && out[before + 1].in - high <= reach
                    && out[before + 1].in >= words[run.lowerBound].start
                // Two clips with other settings (marks, zoom) meet there, but stay two.
                if joins { end = out[before + 1].in }
                let merges = joins && out[before].continues(into: out[before + 1])
                shift(from: before + 1, by: out[before].pace.length(from: out[before].out, to: end))
                out[before].out = end
                if merges { out[before].append(out.remove(at: before + 1)) }
            } else if let after, out[after].source == id, !holdsBefore(after, out, from: high), out[after].in - high <= reach,
                      out[after].in >= words[run.upperBound].start, low < out[after].in {
                let added = out[after].pace.length(from: low, to: out[after].in)
                out[after].in = low
                shift(from: after + 1, by: added)
            } else if high - low > sliver {
                var ids = Set(out.map(\.id))
                let index = before.map { out[$0].source == id ? pastStills($0, out, upTo: low) : $0 + 1 } ?? after ?? out.count
                let at = index < out.count ? starts[index] : map.entries.last?.outputEnd ?? 0
                shift(from: index, by: high - low)
                let sibling = out.first { $0.source == id && $0.freeze == nil }
                var cut = Cut(id: freshId(&ids), source: id, in: low, out: high, outputStart: positioned ? at : nil)
                cut.takeLook(of: sibling)
                out.insert(cut, at: index)
            }
        }
        return out
    }
}

extension Captions {
    /// Drops every caption made from the current transcript, pinned ones included, before a new one replaces it.
    /// Captions the user added themselves stay. True when texts or changes of the user's went with them.
    @discardableResult
    public mutating func removeGenerated() -> Bool {
        // Those from a subtitle file stay.
        func generated(_ caption: RenderTimeline.Caption) -> Bool { caption.origin != nil && !SubtitleImport.isImported(caption) }
        let changed = !suppressed.isEmpty || !overrides.isEmpty || !boundaries.isEmpty || manual.contains(where: generated)
        manual.removeAll(where: generated)
        suppressed = []; overrides = []; boundaries = []
        return changed
    }
}
