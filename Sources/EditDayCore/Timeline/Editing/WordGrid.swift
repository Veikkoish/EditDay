import Foundation

/// A word that is in the output, with the output range it covers.
public struct KeptWord: Sendable, Equatable {
    public var index: Int
    public var outputStart: Double
    public var outputEnd: Double
}

/// The kept words of one source in output order. Build once per content version and reuse during a drag.
/// Kept = the midpoint rule of `CutEditor.keptMask`; punctuation-only words are left out.
public struct WordGrid: Sendable, Equatable {
    public let kept: [KeptWord]
    let words: [Word]
    let map: TimelineMap
    let sourceId: String

    public init(words: [Word], map: TimelineMap, sourceId: String) {
        self.words = words; self.map = map; self.sourceId = sourceId
        var list: [KeptWord] = []
        for (i, w) in words.enumerated() {
            guard !TimelineBuilder.isPunctuationOnly(w.text),
                  map.entryIndex(forSource: w.source ?? sourceId, time: (w.start + w.end) / 2) != nil,
                  let r = TimelineBuilder.outputRange(source: w.source ?? sourceId, from: w.start, to: w.end, map: map)
            else { continue }
            list.append(KeptWord(index: i, outputStart: r.lowerBound, outputEnd: r.upperBound))
        }
        kept = list.sorted { ($0.outputStart, $0.index) < ($1.outputStart, $1.index) }
    }

    public func nearestStart(to t: Double) -> KeptWord? {
        kept.min { abs($0.outputStart - t) < abs($1.outputStart - t) }
    }

    public func nearestEnd(to t: Double) -> KeptWord? {
        kept.min { abs($0.outputEnd - t) < abs($1.outputEnd - t) }
    }

    /// Output range that `.word(startWord)`...`.word(endWord)` anchors map to (as `soloOutputRange` computes it).
    func outputRange(startWord: Int, endWord: Int) -> ClosedRange<Double>? {
        guard words.indices.contains(startWord), words.indices.contains(endWord), startWord <= endWord else { return nil }
        if words[startWord].source != nil || words[endWord].source != nil {
            return TimelineBuilder.anchoredRange(words[startWord], words[endWord], sourceId: sourceId, map: map)
        }
        return TimelineBuilder.outputRange(source: sourceId, from: words[startWord].start, to: words[endWord].end, map: map)
    }
}

public enum TimelineSnap {
    /// Move a range using the nearer of its two edges, preserving its duration.
    public static func moveStart(_ start: Double, duration: Double, to targets: [Double], tolerance: Double) -> Double {
        let offsets = [start, start + duration].compactMap { edge -> Double? in
            guard let target = targets.min(by: { abs($0 - edge) < abs($1 - edge) }),
                  abs(target - edge) <= tolerance else { return nil }
            return target - edge
        }
        return start + (offsets.min(by: { abs($0) < abs($1) }) ?? 0)
    }
    /// The target nearest to `t` within `tolerance` (seconds), else `t`.
    public static func snap(_ t: Double, to targets: [Double], tolerance: Double) -> Double {
        guard let best = targets.min(by: { abs($0 - t) < abs($1 - t) }), abs(best - t) <= tolerance else { return t }
        return best
    }
}
