import Foundation

/// A project cutaway that will not be rendered, and why.
public struct DroppedCutaway: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable {
        case unsupportedKind, unsupportedPlacement, missingAsset
        /// A word anchor without words, or a word index out of range.
        case invalidAnchor
        /// Nothing of the range is left in the kept output.
        case fullyCut
        /// Shorter than `TimelineBuilder.minCutawayDuration`, before or after overlap truncation.
        case tooShort
    }

    public var id: String
    public var reason: Reason
    /// One-line human-readable note.
    public var note: String

    public init(id: String, reason: Reason, note: String) {
        self.id = id; self.reason = reason; self.note = note
    }
}

extension TimelineBuilder {
    public static let minCutawayDuration = 0.5

    /// Maps project cutaways to output time. Word anchors resolve in the transcript's source, `t` anchors in
    /// `talentSourceId`. The range is clamped to kept material: the start moves to the next kept instant, the end
    /// to the previous one. When cutaways overlap, the later start truncates the earlier one.
    static func mapCutaways(_ cutaways: [Cutaway], words: WordTranscript?, map: TimelineMap,
                            talentSourceId: String) -> (kept: [RenderTimeline.Cutaway], dropped: [DroppedCutaway]) {
        var mapped: [RenderTimeline.Cutaway] = []
        var dropped: [DroppedCutaway] = []
        func drop(_ id: String, _ reason: DroppedCutaway.Reason, _ note: String) {
            dropped.append(DroppedCutaway(id: id, reason: reason, note: "cutaway \(id): \(note)"))
        }
        for c in cutaways {
            guard c.kind.rawValue == "photo" || c.kind.rawValue == "video" else {
                drop(c.id, .unsupportedKind, "kind \(c.kind.rawValue) is not rendered yet; skipped"); continue
            }
            guard c.placement.rawValue == "full" else {
                drop(c.id, .unsupportedPlacement, "placement \(c.placement.rawValue) is not rendered yet; skipped"); continue
            }
            guard let asset = c.asset, !asset.isEmpty else {
                drop(c.id, .missingAsset, "no asset; skipped"); continue
            }
            guard let start = sourcePoint(c.start, isEnd: false, words: words, talent: talentSourceId),
                  let end = sourcePoint(c.end, isEnd: true, words: words, talent: talentSourceId),
                  start.source == end.source else {
                drop(c.id, .invalidAnchor, "anchors do not resolve in the transcript; skipped"); continue
            }
            guard let range = outputRange(source: start.source, from: start.time, to: end.time, map: map) else {
                drop(c.id, .fullyCut, "its range is cut from the output"); continue
            }
            guard range.upperBound - range.lowerBound >= minCutawayDuration - 1e-9 else {
                drop(c.id, .tooShort, "shorter than \(minCutawayDuration) s in the output"); continue
            }
            let assetIn = c.params?["in"]?.doubleValue ?? 0
            mapped.append(RenderTimeline.Cutaway(
                id: c.id, kind: c.kind.rawValue, asset: asset, outputStart: range.lowerBound, outputEnd: range.upperBound,
                assetIn: assetIn.isFinite ? max(0, assetIn) : 0, motion: c.motion == "slow-push" ? c.motion : nil))
        }
        // Stable by start: of two cutaways with the same start, the later array entry wins.
        let sorted = mapped.enumerated()
            .sorted { ($0.element.outputStart, $0.offset) < ($1.element.outputStart, $1.offset) }
            .map(\.element)
        var kept: [RenderTimeline.Cutaway] = []
        var nextStart = Double.infinity
        for var c in sorted.reversed() {
            c.outputEnd = min(c.outputEnd, nextStart)
            guard c.duration >= minCutawayDuration - 1e-9 else {
                drop(c.id, .tooShort, "shorter than \(minCutawayDuration) s before the next cutaway starts"); continue
            }
            nextStart = c.outputStart
            kept.append(c)
        }
        return (kept.reversed(), dropped)
    }

    static func sourcePoint(_ anchor: Anchor, isEnd: Bool, words: WordTranscript?,
                            talent: String) -> (source: String, time: Double)? {
        switch anchor {
        case .t(let t):
            return t.isFinite ? (talent, t) : nil
        case .word(let i):
            guard let words, words.words.indices.contains(i) else { return nil }
            let w = words.words[i]
            return (words.source ?? talent, isEnd ? w.end : w.start)
        }
    }

    /// Output range of the kept part of source range [from, to]: from the first kept instant to the end of the
    /// run of consecutive cuts that keep it. Nil when nothing is kept.
    static func outputRange(source: String, from: Double, to: Double, map: TimelineMap) -> ClosedRange<Double>? {
        var result: ClosedRange<Double>?
        for e in map.entries {
            let lo = max(from, e.sourceIn), hi = min(to, e.sourceOut)
            guard e.sourceId == source, hi - lo > 1e-9 else {
                if result != nil { break }
                continue
            }
            let a = e.outputStart + lo - e.sourceIn, b = e.outputStart + hi - e.sourceIn
            result = (result?.lowerBound ?? a)...b
        }
        return result
    }
}
