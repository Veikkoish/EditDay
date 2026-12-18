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
        public var duration: Double { max(0, sourceOut - sourceIn) }
        public var outputEnd: Double { outputStart + duration }
    }

    public let entries: [Entry]

    public init(cuts: [Cut]) {
        var t = 0.0
        var list: [Entry] = []
        for cut in cuts where cut.out > cut.in {
            let e = Entry(cutID: cut.id, sourceId: cut.source, sourceIn: cut.in, sourceOut: cut.out, outputStart: t)
            list.append(e)
            t = e.outputEnd
        }
        entries = list
    }

    /// Total output duration.
    public var duration: Double { entries.last?.outputEnd ?? 0 }

    /// Index of the first entry (array order) whose source range contains `time` (inclusive bounds).
    public func entryIndex(forSource sourceId: String, time: Double) -> Int? {
        entries.firstIndex { $0.sourceId == sourceId && time >= $0.sourceIn && time <= $0.sourceOut }
    }

    /// Output time of a source instant, or nil if that instant was removed.
    public func outputTime(forSource sourceId: String, time: Double) -> Double? {
        guard let i = entryIndex(forSource: sourceId, time: time) else { return nil }
        let e = entries[i]
        return e.outputStart + (time - e.sourceIn)
    }

    /// Source instant shown at output time `t` (nil outside [0, duration]).
    public func sourceTime(forOutput t: Double) -> (sourceId: String, time: Double)? {
        guard let last = entries.last, t >= 0, t <= last.outputEnd + 1e-9 else { return nil }
        let e = entries.first { t + 1e-9 >= $0.outputStart && t + 1e-9 < $0.outputEnd } ?? last
        return (e.sourceId, min(e.sourceOut, e.sourceIn + max(0, t - e.outputStart)))
    }

    /// Kept source ranges of one source, sorted and merged (touching ranges merge).
    public func keptRanges(for sourceId: String) -> [ClosedRange<Double>] {
        let ranges = entries.filter { $0.sourceId == sourceId }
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
        guard let i = entryIndex(forSource: sourceId, time: (w.start + w.end) / 2) else { return nil }
        let e = entries[i]
        return e.outputStart + (min(max(w.start, e.sourceIn), e.sourceOut) - e.sourceIn)
    }

    /// Index of the word being spoken (or last started) at output time `t`, if any.
    public func wordIndex(atOutput t: Double, in words: [Word], sourceId: String) -> Int? {
        guard let s = sourceTime(forOutput: t), s.sourceId == sourceId else { return nil }
        return words.lastIndex { $0.start <= s.time }
    }
}
