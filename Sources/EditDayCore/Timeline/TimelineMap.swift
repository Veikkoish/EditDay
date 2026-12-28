import Foundation

/// Source ↔ output time mapping for a cut list. Cuts play in array order; a source range may
/// appear more than once (the first occurrence wins when mapping source → output). Pure.
public struct TimelineMap: Sendable, Equatable {
    /// One cut placed on the output timeline.
    public struct Entry: Sendable, Equatable {
        public var cutID: String = ""
        public var sourceId: String
        public var sourceIn: Double
        public var sourceOut: Double
        public var outputStart: Double
        public var pace = Pace.normal
        /// The second of the source it stands still on. Its range then only says how long: no word or sound of the source is in it.
        public var freeze: Double?
        public var isFrozen: Bool { freeze != nil }
        /// What is shown of the source: a still shows one moment of it.
        public var shownRange: ClosedRange<Double> { freeze.map { $0...$0 } ?? sourceIn...max(sourceIn, sourceOut) }
        /// Length of the kept source range in source seconds.
        public var sourceSpan: Double { max(0, sourceOut - sourceIn) }
        public var duration: Double { pace.length(from: sourceIn, to: max(sourceIn, sourceOut)) }
        public var outputEnd: Double { outputStart + duration }
        /// Output time of a source instant (clamped into this entry's range).
        public func output(atSource time: Double) -> Double {
            outputStart + pace.length(from: sourceIn, to: min(max(time, sourceIn), sourceOut))
        }
        /// Like `output(atSource:)` but optionally extrapolating past the entry at its playback speed.
        public func output(atSource time: Double, unclamped: Bool) -> Double {
            unclamped ? outputStart + pace.length(from: sourceIn, to: time) : output(atSource: time)
        }
        /// Source instant shown at an output time (clamped into this entry's range).
        public func source(atOutput t: Double) -> Double { freeze ?? cutTime(atOutput: t) }
        /// Where a clip is divided at an output time, on the clock of its `in` and `out`. The same instant, unless it stands still.
        public func cutTime(atOutput t: Double) -> Double {
            min(sourceOut, pace.source(from: sourceIn, after: max(0, t - outputStart)))
        }
    }

    public let entries: [Entry]
    private let minimumDuration: Double
    private let places: [String: Places]

    /// Where one source is on the timeline, for finding an instant without looking at every cut: each word is looked up.
    private struct Places: Sendable, Equatable {
        /// Into `entries`, in array order.
        var indices: [Int] = []
        /// Each range starts where the one before it ends or later, so they can be searched by halving.
        var ascending = true
    }

    public init(cuts: [Cut], minimumDuration: Double = 0) {
        self.minimumDuration = minimumDuration.isFinite ? max(0, minimumDuration) : 0
        var t = 0.0
        var list: [Entry] = []
        for cut in cuts where cut.out > cut.in {
            let e = Entry(cutID: cut.id, sourceId: cut.source, sourceIn: cut.in, sourceOut: cut.out,
                          outputStart: max(t, cut.outputStart ?? t), pace: cut.pace, freeze: cut.freeze)
            list.append(e)
            t = e.outputEnd
        }
        entries = list
        var places: [String: Places] = [:]
        for (i, e) in list.enumerated() where !e.isFrozen {
            if let last = places[e.sourceId]?.indices.last, list[last].sourceOut > e.sourceIn { places[e.sourceId]?.ascending = false }
            places[e.sourceId, default: Places()].indices.append(i)
        }
        self.places = places
    }

    /// Total output duration.
    public var duration: Double { max(entries.last?.outputEnd ?? 0, minimumDuration) }

    /// Index of the first entry (array order) whose source range contains `time` (inclusive bounds).
    public func entryIndex(forSource sourceId: String, time: Double) -> Int? {
        guard let mine = places[sourceId] else { return nil }
        guard mine.ascending else {
            return mine.indices.first { time >= entries[$0].sourceIn && time <= entries[$0].sourceOut }
        }
        let i = Self.firstIndex(mine.indices.count) { entries[mine.indices[$0]].sourceOut >= time }
        guard i < mine.indices.count, time >= entries[mine.indices[i]].sourceIn else { return nil }
        return mine.indices[i]
    }

    /// Index of the entry that begins by `start` and ends after `end`, nil in a gap. Entries never overlap in the output.
    private func entryIndex(begunBy start: Double, endingAfter end: Double) -> Int? {
        let i = Self.firstIndex(entries.count) { end < entries[$0].outputEnd }
        return i < entries.count && start >= entries[i].outputStart ? i : nil
    }

    /// First of `0..<count` that `test` holds for, given that it holds for all after it; `count` if there is none.
    private static func firstIndex(_ count: Int, where test: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if test(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// Whether some footage of the source is in more than one place on the timeline.
    public func playsTwice(_ sourceId: String) -> Bool {
        guard places[sourceId]?.ascending == false else { return false }
        let mine = entries.filter { $0.sourceId == sourceId && !$0.isFrozen }.sorted { $0.sourceIn < $1.sourceIn }
        return zip(mine, mine.dropFirst()).contains { $0.sourceOut > $1.sourceIn + 0.005 }
    }

    /// Output time of a source instant, or nil if that instant was removed.
    public func outputTime(forSource sourceId: String, time: Double) -> Double? {
        guard let i = entryIndex(forSource: sourceId, time: time) else { return nil }
        let e = entries[i]
        return e.output(atSource: time)
    }

    /// Source instant shown at output time `t` (nil outside [0, duration]).
    public func sourceTime(forOutput t: Double) -> (sourceId: String, time: Double)? {
        guard let last = entries.last, t >= 0, t <= last.outputEnd + 1e-9 else { return nil }
        guard let e = entryIndex(begunBy: t + 1e-9, endingAfter: t + 1e-9).map({ entries[$0] })
            ?? (abs(t - last.outputEnd) < 1e-9 ? last : nil) else { return nil }
        return (e.sourceId, e.source(atOutput: t))
    }

    /// Kept source ranges of one source, sorted and merged (touching ranges merge).
    public func keptRanges(for sourceId: String) -> [ClosedRange<Double>] {
        let ranges = entries.filter { $0.sourceId == sourceId && !$0.isFrozen }
            .map { $0.sourceIn...$0.sourceOut }
            .sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for r in ranges {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// Output time of a word's start (by word index into `words`), nil if the word's midpoint was removed.
    /// The word's start is clamped into the entry that keeps its midpoint.
    public func outputStart(ofWord index: Int, in words: [Word], sourceId: String) -> Double? {
        guard words.indices.contains(index) else { return nil }
        let w = words[index]
        guard let i = entryIndex(forSource: w.source ?? sourceId, time: (w.start + w.end) / 2) else { return nil }
        let e = entries[i]
        return e.output(atSource: w.start)
    }

    /// Index of the word being spoken (or last started) at output time `t`, if any.
    public func wordIndex(atOutput t: Double, in words: [Word], sourceId: String) -> Int? {
        if words.contains(where: { $0.source != nil }) {
            guard let entry = entryIndex(begunBy: t + 1e-9, endingAfter: t) else { return nil }
            let now = entries[entry].source(atOutput: t)
            return words.lastIndex {
                $0.start <= now + 1e-9 && entryIndex(forSource: $0.source ?? sourceId, time: ($0.start + $0.end) / 2) == entry
            }
        }
        guard let s = sourceTime(forOutput: t), s.sourceId == sourceId else { return nil }
        return words.lastIndex { $0.start <= s.time }
    }
}
