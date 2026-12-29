import Foundation

/// Captions in another language. The original captions keep their text, times and edits; a translation only changes what is drawn and
/// written as subtitles (`RenderTimeline.translated`). It is found again like an override, so it survives cuts and moves.
public enum CaptionTranslations {
    /// One caption to translate, or several that a cut made out of one card.
    public struct Unit: Sendable, Equatable {
        /// Position of its first caption in `RenderTimeline.captions`: how it is named.
        public var index: Int
        public var original: String
        /// Nil: none yet, or the phrase it went on with is not before it any more. Empty: the text before it stays.
        public var text: String?
        /// What is drawn: `text`, or the one that stays. Nil = the original.
        public var drawn: String?
        /// The unit whose text is drawn.
        var lead: Int
        /// The original was changed after it was translated.
        public var isStale: Bool
        /// First of a sentence or of what is said after a pause: phrases are translated together.
        public var beginsPhrase: Bool
    }

    /// Which unit each of `RenderTimeline.captions` belongs to, by index: pieces of one generated card share one, a caption the user made has its own.
    public static func owners(_ detailed: TimelineBuilder.Detailed) -> [Int] {
        var first: [Int: Int] = [:]
        return zip(detailed.timeline.captions, detailed.captionCards).enumerated().map { i, pair in
            guard !pair.0.isManual, pair.1 >= 0 else { return i }
            if let owner = first[pair.1] { return owner }
            first[pair.1] = i
            return i
        }
    }

    public static func units(_ language: SpeechLanguage, project: Project, detailed: TimelineBuilder.Detailed, words: [Word]?) -> [Unit] {
        let owners = owners(detailed), captions = detailed.timeline.captions
        let entries = project.captions.translations.first { $0.language == language.code }?.cards ?? []
        var units: [Unit] = []
        for (i, owner) in owners.enumerated() {
            if owner != i {
                if let at = units.lastIndex(where: { $0.index == owner }) { units[at].original = TextPieces.join([units[at].original, SubtitleImport.unwrapped(captions[i].text)]) }
                continue
            }
            let before = i > 0 ? captions[i - 1] : nil
            let ended = before.map { captions[i].start - $0.end >= Subtitles.pause || endsSentence($0, words) } ?? true
            var unit = Unit(index: i, original: SubtitleImport.unwrapped(captions[i].text), lead: i, isStale: false, beginsPhrase: ended)
            if let entry = entry(for: i, in: entries, detailed: detailed, words: words) {
                if !entry.text.isEmpty { (unit.text, unit.drawn) = (entry.text, entry.text) } else if let last = units.last, last.drawn != nil,
                    follows(entry, last.lead, detailed: detailed, words: words) {
                    (unit.text, unit.drawn, unit.lead) = ("", last.drawn, last.lead)
                }
            }
            units.append(unit)
        }
        for i in units.indices {
            guard units[i].text != nil, let entry = entry(for: units[i].index, in: entries, detailed: detailed, words: words) else { continue }
            units[i].isStale = !entry.original.isEmpty && plain(entry.original) != plain(units[i].original)
        }
        return units
    }

    /// The captions as drawn in `language`, one for one with the originals: what has no translation stays as it is.
    static func apply(_ language: SpeechLanguage, project: Project, detailed: TimelineBuilder.Detailed, words: [Word]?) -> [RenderTimeline.Caption] {
        let owners = owners(detailed), cards = detailed.captionCards
        let units = Dictionary(units(language, project: project, detailed: detailed, words: words).map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [RenderTimeline.Caption] = []
        for (i, caption) in detailed.timeline.captions.enumerated() {
            var caption = caption
            if let unit = units[owners[i]], var text = unit.drawn {
                // As long as a subtitle line: on several lines, like the line it stands for.
                if SubtitleImport.isImported(caption) || text.contains("\n") {
                    text = SubtitleImport.wrapped(SubtitleImport.unwrapped(text), width: SubtitleImport.lineWidth(project.format))
                }
                caption.text = text
                // Also both halves of a caption the user split find the text of the whole: it stays, rather than being said twice.
                let goesOn = owners[i] != i || unit.text?.isEmpty == true || i > 0 && cards[i] >= 0 && cards[i] == cards[i - 1]
                caption.continues = goesOn && out.last?.continues != nil && out.last?.text == text
            }
            // The words of a translation are said at no known time.
            if caption.continues != nil { caption.tokens = nil }
            out.append(caption)
        }
        return out
    }

    /// Replaces or adds the texts of units, by index. Entries of cards that are not there now are kept.
    /// Returns the indices that are no unit.
    public static func set(_ texts: [Int: String], language: SpeechLanguage, project: inout Project, detailed: TimelineBuilder.Detailed, words: [Word]?) -> [Int] {
        let units = Dictionary(units(language, project: project, detailed: detailed, words: words).map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
        let unknown = texts.keys.filter { units[$0] == nil }.sorted()
        guard unknown.isEmpty else { return unknown }
        let place = project.captions.translations.firstIndex { $0.language == language.code } ?? {
            project.captions.translations.append(Captions.Translation(language: language.code))
            return project.captions.translations.count - 1
        }()
        // What stayed before this goes on staying, with whatever is written before it now.
        let stayed = Set(units.values.filter { $0.text?.isEmpty == true }.map(\.index))
        var cards = project.captions.translations[place].cards
        for (index, text) in texts.sorted(by: { $0.key < $1.key }) {
            guard let unit = units[index] else { continue }
            var card = anchor(index, detailed: detailed, words: words)
            card.original = unit.original
            card.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let old = entry(for: index, in: cards, detailed: detailed, words: words), let at = cards.firstIndex(of: old) {
                // A caption the user moved keeps what its card had: another caption may still be that card.
                if old.caption == card.caption { cards[at] = card; continue }
            }
            cards.append(card)
        }
        var lead: Int?, changed = false
        for unit in units.values.sorted(by: { $0.index < $1.index }) {
            let at = entry(for: unit.index, in: cards, detailed: detailed, words: words).flatMap { cards.firstIndex(of: $0) }
            if texts[unit.index] != nil { changed = true }
            guard let at else { (lead, changed) = (nil, false); continue }
            guard cards[at].text.isEmpty else {
                lead = unit.index
                changed = texts[unit.index] != nil
                continue
            }
            let isNew = cards[at].afterStart == nil && cards[at].afterCaption == nil
            if let lead, texts[unit.index] != nil || changed && (isNew || stayed.contains(unit.index)) {
                let anchor = anchor(lead, detailed: detailed, words: words)
                (cards[at].afterStart, cards[at].afterSource, cards[at].afterCaption) = (anchor.start, anchor.source, anchor.caption)
            } else if !stayed.contains(unit.index) { lead = nil }
        }
        project.captions.translations[place].cards = cards
        return []
    }

    // MARK: - Finding a card again

    private static func anchor(_ index: Int, detailed: TimelineBuilder.Detailed, words: [Word]?) -> Captions.Translation.Card {
        let caption = detailed.timeline.captions[index], place = detailed.captionCards[index]
        guard !caption.isManual, detailed.cards.indices.contains(place) else { return .init(caption: caption.id, original: "", text: "") }
        let card = detailed.cards[place]
        return .init(start: card.start, end: card.end, source: source(of: card, words), original: "", text: "")
    }

    /// Whether the phrase that `entry` goes on with began with the caption at `index`.
    private static func follows(_ entry: Captions.Translation.Card, _ index: Int, detailed: TimelineBuilder.Detailed, words: [Word]?) -> Bool {
        if let id = entry.afterCaption { return detailed.timeline.captions[index].id == id }
        let place = detailed.captionCards[index]
        guard let start = entry.afterStart, detailed.cards.indices.contains(place) else { return false }
        let card = detailed.cards[place]
        if let a = entry.afterSource, let b = source(of: card, words), a != b { return false }
        return abs(card.start - start) <= CaptionOverrides.anchorTolerance + 1e-9
    }

    private static func source(of card: CaptionCard, _ words: [Word]?) -> String? {
        guard let words, let first = card.firstWord, words.indices.contains(first) else { return nil }
        return words[first].source
    }

    /// The last entry that fits: by the caption's id, else by when its card is said.
    private static func entry(for index: Int, in entries: [Captions.Translation.Card], detailed: TimelineBuilder.Detailed,
                              words: [Word]?) -> Captions.Translation.Card? {
        let caption = detailed.timeline.captions[index], place = detailed.captionCards[index]
        if caption.isManual, let own = entries.last(where: { $0.caption == caption.id }) { return own }
        guard detailed.cards.indices.contains(place) else { return nil }
        let card = detailed.cards[place], source = source(of: card, words)
        func distance(_ e: Captions.Translation.Card) -> Double { abs((e.start ?? .infinity) - card.start) }
        return entries.filter { entry in
            guard entry.caption == nil, distance(entry) <= CaptionOverrides.anchorTolerance + 1e-9 else { return false }
            if let a = entry.source, let b = source, a != b { return false }
            return entry.end.map { abs($0 - card.end) <= CaptionOverrides.endTolerance + 1e-9 } ?? true
        }.min { distance($0) < distance($1) }
    }

    /// Captions lose their full stops; the words still have them.
    private static func endsSentence(_ caption: RenderTimeline.Caption, _ words: [Word]?) -> Bool {
        if RetakeDetector.endsSentence(caption.text) { return true }
        guard let words, let last = caption.tokens?.last?.word, words.indices.contains(last) else { return false }
        return RetakeDetector.endsSentence(words[last].text)
    }

    private static func plain(_ text: String) -> [String] { TextNormalizer.tokens(text) }
}
