import Foundation

/// Builds a `RenderTimeline` (output time) from project cuts + words/captions. Pure and deterministic.
///
/// Caption mapping (with words): a card keeps the words whose [start, end] midpoint lies in a kept
/// range. Kept words are grouped into runs that stay in one output segment (or in segments that are
/// contiguous in source time); a card whose words span a removed range is split at the cut. Card
/// times are the mapped first-word start / last-word end, clamped to the segment. Gaps shorter than
/// `closeGap` are closed by extending the previous card, then cards still shorter than `minCardDuration`
/// are held on screen up to it (never into the next card). A short card is never dropped: its words are spoken. Without words, cards are mapped by time only (kept if fully inside one kept range).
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
        /// Cutaways that are switched off, where they would play. Never drawn; edits see them (`editing`).
        public var hiddenCutaways: [RenderTimeline.Cutaway] = []

        /// The timeline as edits see it: hidden cutaways keep their places. Not for drawing.
        public var editing: RenderTimeline {
            guard !hiddenCutaways.isEmpty else { return timeline }
            var all = timeline
            all.cutaways += hiddenCutaways
            return all
        }
    }

    public static let minCardDuration = 0.25
    public static let closeGap = 0.15
    /// Segments whose source ranges touch within this tolerance count as contiguous.
    static let contiguity = 0.05

    public static func build(project: Project, words: WordTranscript?, captions: [CaptionCard]?,
                             style: CaptionStyle) -> RenderTimeline {
        buildDetailed(project: project, words: words, captions: captions, style: style).timeline
    }

    /// `hidden`: cutaways that `project` leaves out because they are switched off.
    public static func buildDetailed(project: Project, words: WordTranscript?, captions: [CaptionCard]?,
                                     style: CaptionStyle, hidden off: [Cutaway] = []) -> Detailed {
        let cuts = effectiveCuts(project)
        let pictureEnd = TimelineMap(cuts: cuts).duration
        // Older projects may retain a trailing sequence end after a picture was shortened.
        // Placed items determine the current end, including independent audio.
        let audioEnd = (project.audioMix?.tracks ?? []).compactMap(\.outputEnd).max() ?? 0
        let graphicEnd = project.cutaways.filter {
            ["photo", "video", "motion"].contains($0.kind.rawValue) && $0.placement.isRendered
                && $0.asset?.isEmpty == false
        }.compactMap { $0.manualRange?.upperBound }.filter(\.isFinite).max() ?? 0
        // While a subtitle file is in, its captions are the only ones.
        let imported = SubtitleImport.hasImported(project)
        let manual = imported ? project.captions.manual.filter(SubtitleImport.isImported) : project.captions.manual
        let captionEnd = manual.map(\.end).filter(\.isFinite).max() ?? 0
        let map = TimelineMap(cuts: cuts, minimumDuration: max(0, audioEnd, graphicEnd, captionEnd))
        let segments = zip(cuts.filter { $0.out > $0.in }, map.entries).map { cut, e in
            var segment = RenderTimeline.Segment(sourceId: e.sourceId, sourceIn: e.sourceIn, sourceOut: e.sourceOut,
                                                 outputStart: e.outputStart, cropMode: cut.crop?.mode ?? "center",
                                                 includeAudio: cut.includeAudio, speed: e.pace.speed, adjust: cut.adjust,
                                                 zoomKeyframes: cut.zoomKeyframes)
            segment.cutID = cut.id
            segment.freeze = e.freeze
            segment.ramp = e.pace.ramp
            segment.highlights = cut.highlights.map { $0.filter(\.isValid) }.flatMap { $0.isEmpty ? nil : $0 }
            segment.videoGrade = cut.videoGrade
            segment.hidden = cut.hidden
            segment.transition = cut.transition
            segment.transform = cut.transform.flatMap { $0.isValid && !$0.isIdentity ? $0 : nil }
            segment.fades = cut.fades.flatMap { $0.isValid && $0.fadeIn + $0.fadeOut > 0 ? $0 : nil }
            segment.orientation = cut.orientation.isRest ? nil : cut.orientation
            segment.punchIn = cut.zoomKeyframes?.isEmpty == false ? nil : cut.punchIn.flatMap { $0.isValid ? $0 : nil }
            segment.followsFace = cut.crop?.followsFace == true ? true : nil
            segment.backdrop = cut.backdrop.flatMap { $0.blur == nil ? nil : $0 }
            segment.stabilize = cut.stabilize.flatMap { $0.isValid ? $0 : nil }
            return segment
        }
        let speechSource = words?.source ?? talentSource(project)?.id ?? cuts.first?.source ?? ""
        var cards = captions
        if cards == nil, let words {
            let opts = CaptionOptions(style: style, language: words.spoken)
            cards = CaptionGrouper.group(words.words, options: opts)
        }
        if let grouped = cards, let words, !project.captions.boundaries.isEmpty {
            cards = CaptionBoundaries.apply(project.captions.boundaries, to: grouped, words: words.words).cards
        }
        var out: [Mapped] = []
        let overrides = CaptionOverrides.resolve(project.captions.overrides, cards: cards ?? [])
        let keys = (cards ?? []).map(\.originKey)
        let marks = words.map { CaptionKeywords.located(project.captions.keywords, in: $0) } ?? [:]
        let regrouped = hiddenRanges(project.captions.suppressed, missingFrom: keys)
        if let cards {
            if let words {
                out = mapCards(cards, words: words.words, map: map, sourceId: speechSource, lowercase: style.lowercase,
                               language: words.spoken, overrides: overrides, hidden: regrouped, keywords: marks)
            } else {
                out = mapCardsByTime(cards, map: map, sourceId: speechSource, overrides: overrides, hidden: regrouped)
            }
        }
        let closed = holdShortCards(closeGaps(out.map(\.caption)), duration: pictureEnd)
        var counts: [String: Int] = [:]
        for i in out.indices {
            let key = keys[out[i].card]
            out[i].caption = closed[i]
            out[i].caption.origin = key
            out[i].caption.identity = "caption-\(key)-\(counts[key, default: 0])"
            counts[key, default: 0] += 1
        }
        let hidden = Set(project.captions.suppressed)
        out.removeAll { hidden.contains($0.caption.origin ?? "") }
        if imported { out.removeAll() }
        for var caption in manual where caption.start < map.duration && caption.hidden != true {
            caption.end = min(caption.end, map.duration)
            if imported { caption.text = SubtitleImport.wrapped(SubtitleImport.unwrapped(caption.text), width: SubtitleImport.lineWidth(project.format)) }
            out.append(Mapped(caption: caption, card: keys.firstIndex { $0 == caption.origin } ?? -1))
        }
        out.sort { $0.caption.start < $1.caption.start }
        let cutaways = mapCutaways(project.cutaways, words: words, map: map,
                                   talentSourceId: talentSource(project)?.id ?? speechSource, format: project.format)
        var timeline = RenderTimeline(width: project.format.width, height: project.format.height,
                                      fps: project.format.fps, segments: segments, captions: out.map(\.caption),
                                      cutaways: cutaways.kept, background: background(of: project))
        timeline.compositionSections = project.compositionSections ?? []
        timeline.grade = project.grade
        timeline.captionLook = CaptionLook(style)
        if let mix = project.audioMix, mix.tracks.contains(where: \.ducks) {
            timeline.speech = HeardSpeech.find(in: project, mix: mix, words: words, map: map)
        }
        let visibleEnd = max(pictureEnd, audioEnd, cutaways.kept.map(\.outputEnd).max() ?? 0,
                             timeline.captions.map(\.end).max() ?? 0)
        timeline.sequenceEnd = visibleEnd > pictureEnd ? visibleEnd : nil
        // A trim can leave a section past the current end; keep only the part that is still on the timeline.
        let endMs = Int((timeline.duration * 1000).rounded())
        timeline.compositionSections = timeline.compositionSections.compactMap { section in
            guard section.endMs > endMs else { return section }
            var clipped = section
            clipped.endMs = endMs
            return clipped.endMs > clipped.startMs ? clipped : nil
        }
        var detailed = Detailed(timeline: timeline, captionCards: out.map(\.card), cards: cards ?? [], map: map,
                        droppedCutaways: cutaways.dropped,
                        hiddenCutaways: hiddenCutaways(off, words: words, cuts: cuts, end: map.duration,
                                                       talentSourceId: talentSource(project)?.id ?? speechSource, format: project.format))
        if let shown = project.captions.shown, project.captions.translations.contains(where: { $0.language == shown }) {
            detailed.timeline.translated = CaptionTranslations.apply(SpeechLanguage(stored: shown), project: project, detailed: detailed, words: words?.words)
        }
        return detailed
    }

    /// A mapped caption and its grouped-card index.
    struct Mapped { var caption: RenderTimeline.Caption; var card: Int }

    static func talentSource(_ project: Project) -> Source? {
        project.sources.first { $0.role == .talent } ?? project.sources.first
    }

    /// Project cuts, or the whole first talent source when there are none.
    public static func effectiveCuts(_ project: Project) -> [Cut] {
        if !project.cuts.isEmpty || project.timelineCleared == true { return project.cuts }
        guard let src = talentSource(project), src.duration > 0 else { return [] }
        return [Cut(id: "c1", source: src.id, in: 0, out: src.duration)]
    }

    // MARK: - Captions with words

    /// Source ranges of hidden cards that no longer exist because the words were grouped anew. What was said there
    /// stays hidden, whichever card it is in now.
    static func hiddenRanges(_ suppressed: [String], missingFrom keys: [String]) -> [ClosedRange<Double>] {
        let current = Set(keys)
        return suppressed.filter { !current.contains($0) }.compactMap(CaptionCard.sourceRange(ofKey:))
    }

    /// Words of hidden cards. Times are only comparable within one source, so words that name their own source are
    /// hidden only where a run of them starts and ends exactly like the card did.
    static func hiddenWords(_ hidden: [ClosedRange<Double>], words: [Word]) -> Set<Int> {
        guard !hidden.isEmpty else { return [] }
        var out = Set(words.indices.filter { i in
            words[i].source == nil && hidden.contains { $0.contains((words[i].start + words[i].end) / 2) }
        })
        guard words.contains(where: { $0.source != nil }) else { return out }
        for range in hidden {
            let runs = words.indices.filter { words[$0].start == range.lowerBound && words[$0].source != nil }.compactMap { first in
                words[first...].prefix { $0.source == words[first].source }.firstIndex { $0.end == range.upperBound }.map { first...$0 }
            }
            // The same times in two recordings: no way to tell which one was meant.
            if runs.count == 1, let run = runs.first { out.formUnion(run) }
        }
        return out
    }

    struct MappedWord { var index: Int; var entry: Int; var start: Double; var end: Double }

    static func mapCards(_ cards: [CaptionCard], words: [Word], map: TimelineMap, sourceId: String,
                         lowercase: Bool, language: SpeechLanguage = .english, overrides: [Int: String] = [:], hidden: [ClosedRange<Double>] = [],
                         keywords: [Int: [String]] = [:]) -> [Mapped] {
        var result: [Mapped] = []
        let gone = hiddenWords(hidden, words: words)
        for (cardIndex, card) in cards.enumerated() {
            let override = overrides[cardIndex]
            if override?.isEmpty == true { continue }
            let idx = wordIndices(of: card, in: words)
            var mapped: [MappedWord] = []
            for i in idx {
                let w = words[i]
                guard !isPunctuationOnly(w.text) || !mapped.isEmpty else { continue }
                if gone.contains(i) { continue }
                guard let ei = map.entryIndex(forSource: w.source ?? sourceId, time: (w.start + w.end) / 2) else { continue }
                let e = map.entries[ei]
                var lo = ei, hi = ei
                while lo > 0, map.entries[lo].sourceIn > w.start,
                      exactJoin(map.entries[lo - 1], map.entries[lo]) { lo -= 1 }
                while hi + 1 < map.entries.count, map.entries[hi].sourceOut < w.end,
                      exactJoin(map.entries[hi], map.entries[hi + 1]) { hi += 1 }
                let s = e.output(atSource: min(max(w.start, map.entries[lo].sourceIn), map.entries[hi].sourceOut), unclamped: true)
                let en = e.output(atSource: min(max(w.end, map.entries[lo].sourceIn), map.entries[hi].sourceOut), unclamped: true)
                mapped.append(MappedWord(index: i, entry: ei, start: s, end: en))
            }
            for run in splitRuns(mapped, map: map) {
                guard let first = run.first, let last = run.last else { continue }
                let start = first.start, end = max(last.end, start)
                let text = override ?? cardText(run.map { words[$0.index].text }, lowercase: lowercase, language: language)
                guard !text.isEmpty else { continue }
                var caption = RenderTimeline.Caption(text: text, start: start, end: end)
                caption.tokens = run.map { .init(text: words[$0.index].text, start: $0.start, word: $0.index) }
                // Typed words take the times of the ones they stand for.
                if override != nil { caption.tokens = CaptionWords.aligned(text, to: caption) }
                CaptionKeywords.mark(&caption, keywords)
                result.append(Mapped(caption: caption, card: cardIndex))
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
                    || (m.entry > prev.entry && (prev.entry..<m.entry).allSatisfy { contiguous(map.entries[$0], map.entries[$0 + 1]) })
                if m.index != prev.index + 1 || !sameOrAdjacent {
                    runs.append(current); current = []
                }
            }
            current.append(m)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    static func exactJoin(_ a: TimelineMap.Entry, _ b: TimelineMap.Entry) -> Bool {
        !a.isFrozen && !b.isFrozen && a.sourceId == b.sourceId && abs(b.sourceIn - a.sourceOut) < 1e-9
            && abs(b.outputStart - a.outputEnd) < 1e-9
    }

    static func contiguous(_ a: TimelineMap.Entry, _ b: TimelineMap.Entry) -> Bool {
        !a.isFrozen && !b.isFrozen && a.sourceId == b.sourceId && abs(b.sourceIn - a.sourceOut) <= contiguity
            && abs(b.outputStart - a.outputEnd) < 1e-9
    }

    static let trailingPunctuation: Set<Character> = TextPieces.sentenceEnders.union([",", ";", ":", "、", "，", "；", "：", "،", "؛"])

    /// Nothing that is said: "-", "…". A lone "&", "+" or "%" is a word, and an emoji is meant to be seen.
    static func isPunctuationOnly(_ s: String) -> Bool {
        !s.contains { $0.isLetter || $0.isNumber || spokenSymbols.contains($0) || $0.isCurrencySymbol
            || $0.unicodeScalars.first?.properties.isEmojiPresentation == true }
    }

    private static let spokenSymbols: Set<Character> = ["&", "+", "=", "%", "@", "#", "°", "×", "÷", "±"]

    /// Joins word texts, drops punctuation-only words at the start, strips trailing sentence punctuation.
    static func cardText(_ texts: [String], lowercase: Bool, language: SpeechLanguage = .english) -> String {
        var parts = texts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        while let f = parts.first, isPunctuationOnly(f) { parts.removeFirst() }
        var text = TextPieces.join(parts)
        while let c = text.last, trailingPunctuation.contains(c) || c == " " { text.removeLast() }
        text.removeAll { TextPieces.openingMarks.contains($0) }
        return lowercase ? language.lowercased(text) : text
    }

    // MARK: - Captions without words

    static func mapCardsByTime(_ cards: [CaptionCard], map: TimelineMap, sourceId: String,
                               overrides: [Int: String] = [:], hidden: [ClosedRange<Double>] = []) -> [Mapped] {
        cards.enumerated().compactMap { index, card -> Mapped? in
            if hidden.contains(where: { $0.contains((card.start + card.end) / 2) }) { return nil }
            let text = overrides[index] ?? card.text
            guard !text.isEmpty, card.end > card.start,
                  let first = map.entries.firstIndex(where: {
                      !$0.isFrozen && $0.sourceId == sourceId && card.start >= $0.sourceIn && card.start < $0.sourceOut
                  }) else { return nil }
            var last = first
            while map.entries[last].sourceOut < card.end {
                guard last + 1 < map.entries.count, exactJoin(map.entries[last], map.entries[last + 1]) else { return nil }
                last += 1
            }
            let e = map.entries[first]
            let s = e.output(atSource: card.start, unclamped: true)
            return Mapped(caption: .init(text: text, start: s, end: s + e.pace.length(from: card.start, to: card.end)), card: index)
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

    /// Extends cards shorter than `minCardDuration`, up to the next card's start or the end of the video.
    static func holdShortCards(_ cards: [RenderTimeline.Caption], duration: Double) -> [RenderTimeline.Caption] {
        var out = cards
        for i in out.indices where out[i].end - out[i].start < minCardDuration {
            let next = i + 1 < out.count ? out[i + 1].start : duration
            out[i].end = max(out[i].end, min(out[i].start + minCardDuration, next, duration))
        }
        return out
    }
}
