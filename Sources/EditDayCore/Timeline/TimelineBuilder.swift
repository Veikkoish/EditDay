import Foundation

/// Builds a `RenderTimeline` (output time) from project cuts + words/captions. Pure and deterministic.
///
/// Caption mapping (with words): a card keeps the words whose [start, end] midpoint lies in a kept
/// range. Kept words are grouped into runs that stay in one output segment (or in segments that are
/// contiguous in source time); a card whose words span a removed range is split at the cut. Card
/// times are the mapped first-word start / last-word end, clamped to the segment. Cards shorter than
/// `minCardDuration` are dropped, then gaps shorter than `closeGap` are closed by extending the
/// previous card. Without words, cards are mapped by time only (kept if fully inside one kept range).
/// `project.captions.overrides` replace card texts (see `CaptionOverrides`).
public enum TimelineBuilder {
    /// A timeline plus, for each `timeline.captions[i]`, the grouped-card index it came from.
    public struct Detailed: Sendable, Equatable {
        public var timeline: RenderTimeline
        /// Parallel to `timeline.captions`.
        public var captionCards: [Int]
        /// The cards the captions were mapped from: the `captions` argument or the style's grouping, with
        /// `project.captions.boundaries` applied. Card indices (overrides, split/merge) index into these.
        public var cards: [CaptionCard]
        public var map: TimelineMap
        /// Project cutaways that are not in `timeline.cutaways`, with the reason.
        public var droppedCutaways: [DroppedCutaway] = []
    }

    public static let minCardDuration = 0.25
    public static let closeGap = 0.15
    /// Segments whose source ranges touch within this tolerance count as contiguous.
    static let contiguity = 0.05

    public static func build(project: Project, words: WordTranscript?, captions: [CaptionCard]?,
                             style: CaptionStyle) -> RenderTimeline {
        buildDetailed(project: project, words: words, captions: captions, style: style).timeline
    }

    public static func buildDetailed(project: Project, words: WordTranscript?, captions: [CaptionCard]?,
                                     style: CaptionStyle) -> Detailed {
        let cuts = effectiveCuts(project)
        let map = TimelineMap(cuts: cuts)
        let segments = zip(cuts.filter { $0.out > $0.in }, map.entries).map { cut, e in
            RenderTimeline.Segment(sourceId: e.sourceId, sourceIn: e.sourceIn, sourceOut: e.sourceOut,
                                   outputStart: e.outputStart, cropMode: cut.crop?.mode ?? "center")
        }
        let speechSource = words?.source ?? talentSource(project)?.id ?? cuts.first?.source ?? ""
        var cards = captions
        if cards == nil, let words {
            let opts = CaptionOptions(style: style)
            cards = CaptionGrouper.group(words.words, options: opts)
        }
        if let grouped = cards, let words, !project.captions.boundaries.isEmpty {
            cards = CaptionBoundaries.apply(project.captions.boundaries, to: grouped, words: words.words).cards
        }
        var out: [Mapped] = []
        let overrides = CaptionOverrides.resolve(project.captions.overrides, cards: cards ?? [])
        if let cards {
            if let words {
                out = mapCards(cards, words: words.words, map: map, sourceId: speechSource, lowercase: style.lowercase,
                               overrides: overrides)
            } else {
                out = mapCardsByTime(cards, map: map, sourceId: speechSource, overrides: overrides)
            }
        }
        let closed = closeGaps(out.map(\.caption))
        let cutaways = mapCutaways(project.cutaways, words: words, map: map,
                                   talentSourceId: talentSource(project)?.id ?? speechSource)
        let timeline = RenderTimeline(width: project.format.width, height: project.format.height,
                                      fps: project.format.fps, segments: segments, captions: closed,
                                      cutaways: cutaways.kept, background: background(of: project))
        return Detailed(timeline: timeline, captionCards: out.map(\.card), cards: cards ?? [], map: map,
                        droppedCutaways: cutaways.dropped)
    }

    /// A mapped caption and its grouped-card index.
    struct Mapped { var caption: RenderTimeline.Caption; var card: Int }

    static func talentSource(_ project: Project) -> Source? {
        project.sources.first { $0.role == .talent } ?? project.sources.first
    }

    /// Project cuts, or the whole first talent source when there are none.
    public static func effectiveCuts(_ project: Project) -> [Cut] {
        if !project.cuts.isEmpty { return project.cuts }
        guard let src = talentSource(project), src.duration > 0 else { return [] }
        return [Cut(id: "c1", source: src.id, in: 0, out: src.duration)]
    }

    // MARK: - Captions with words

    struct MappedWord { var index: Int; var entry: Int; var start: Double; var end: Double }

    static func mapCards(_ cards: [CaptionCard], words: [Word], map: TimelineMap, sourceId: String,
                         lowercase: Bool, overrides: [Int: String] = [:]) -> [Mapped] {
        var result: [Mapped] = []
        for (cardIndex, card) in cards.enumerated() {
            let override = overrides[cardIndex]
            if override?.isEmpty == true { continue }
            let idx = wordIndices(of: card, in: words)
            var mapped: [MappedWord] = []
            for i in idx {
                let w = words[i]
                guard !isPunctuationOnly(w.text) || !mapped.isEmpty else { continue }
                guard let ei = map.entryIndex(forSource: sourceId, time: (w.start + w.end) / 2) else { continue }
                let e = map.entries[ei]
                let s = e.outputStart + (min(max(w.start, e.sourceIn), e.sourceOut) - e.sourceIn)
                let en = e.outputStart + (min(max(w.end, e.sourceIn), e.sourceOut) - e.sourceIn)
                mapped.append(MappedWord(index: i, entry: ei, start: s, end: en))
            }
            for run in splitRuns(mapped, map: map) {
                guard let first = run.first, let last = run.last else { continue }
                let start = first.start, end = max(last.end, start)
                guard end - start >= minCardDuration else { continue }
                let text = override ?? cardText(run.map { words[$0.index].text }, lowercase: lowercase)
                guard !text.isEmpty else { continue }
                result.append(Mapped(caption: .init(text: text, start: start, end: end), card: cardIndex))
                if override != nil { break }  // the override text goes on the first run only
            }
        }
        return result.sorted { $0.caption.start < $1.caption.start }
    }

    /// Word indices of a card: its firstWord...lastWord if present, else words whose midpoint lies in it.
    static func wordIndices(of card: CaptionCard, in words: [Word]) -> [Int] {
        if let f = card.firstWord, let l = card.lastWord, f <= l, f >= 0, l < words.count {
            return Array(f...l)
        }
        return words.indices.filter {
            let m = (words[$0].start + words[$0].end) / 2
            return m >= card.start && m <= card.end
        }
    }

    /// Splits mapped words wherever a word was dropped or the output jumps across a removed range.
    static func splitRuns(_ mapped: [MappedWord], map: TimelineMap) -> [[MappedWord]] {
        var runs: [[MappedWord]] = []
        var current: [MappedWord] = []
        for m in mapped {
            if let prev = current.last {
                let sameOrAdjacent = prev.entry == m.entry
                    || (m.entry == prev.entry + 1 && contiguous(map.entries[prev.entry], map.entries[m.entry]))
                if m.index != prev.index + 1 || !sameOrAdjacent {
                    runs.append(current); current = []
                }
            }
            current.append(m)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    static func contiguous(_ a: TimelineMap.Entry, _ b: TimelineMap.Entry) -> Bool {
        a.sourceId == b.sourceId && abs(b.sourceIn - a.sourceOut) <= contiguity
    }

    static let trailingPunctuation: Set<Character> = [".", ",", "?", "!", "…", ";", ":"]

    static func isPunctuationOnly(_ s: String) -> Bool {
        !s.contains { $0.isLetter || $0.isNumber }
    }

    /// Joins word texts, drops punctuation-only words at the start, strips trailing sentence punctuation.
    static func cardText(_ texts: [String], lowercase: Bool) -> String {
        var parts = texts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        while let f = parts.first, isPunctuationOnly(f) { parts.removeFirst() }
        var text = parts.joined(separator: " ")
        while let c = text.last, trailingPunctuation.contains(c) || c == " " { text.removeLast() }
        return lowercase ? text.lowercased() : text
    }

    // MARK: - Captions without words

    static func mapCardsByTime(_ cards: [CaptionCard], map: TimelineMap, sourceId: String,
                               overrides: [Int: String] = [:]) -> [Mapped] {
        cards.enumerated().compactMap { index, card -> Mapped? in
            let text = overrides[index] ?? card.text
            guard !text.isEmpty, card.end - card.start >= minCardDuration,
                  let e = map.entries.first(where: {
                      $0.sourceId == sourceId && card.start >= $0.sourceIn && card.end <= $0.sourceOut
                  }) else { return nil }
            let s = e.outputStart + card.start - e.sourceIn
            return Mapped(caption: .init(text: text, start: s, end: s + card.end - card.start), card: index)
        }.sorted { $0.caption.start < $1.caption.start }
    }

    // MARK: - Gap closing

    /// Extends each card's end to the next card's start when the gap is shorter than `closeGap`,
    /// and trims overlaps.
    static func closeGaps(_ cards: [RenderTimeline.Caption]) -> [RenderTimeline.Caption] {
        var out = cards
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].start : Double.infinity
            if next < out[i].end { out[i].end = max(out[i].start, next) }
            else if next - out[i].end < closeGap { out[i].end = next }
        }
        return out
    }
}
