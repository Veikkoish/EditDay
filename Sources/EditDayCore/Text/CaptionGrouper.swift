import Foundation

/// Caption grouping rules (PLAN §5.1 rule 5).
public struct CaptionOptions: Sendable, Equatable {
    public var maxWords: Int
    /// A card is closed before a word that would push its text past this many characters.
    public var maxChars: Int
    /// Split when the silence between two words exceeds this (seconds).
    public var splitGap: Double
    /// Gaps between cards shorter than this are closed by extending the previous card (seconds).
    public var closeGap: Double
    /// Lowercase card text (CapCut "as spoken" look).
    public var lowercase: Bool
    /// Decides what a small letter is.
    public var language: SpeechLanguage

    public init(maxWords: Int = 3, maxChars: Int = 14, splitGap: Double = 0.2, closeGap: Double = 0.15, lowercase: Bool = false,
                language: SpeechLanguage = .english) {
        self.maxWords = maxWords; self.maxChars = maxChars; self.splitGap = splitGap
        self.closeGap = closeGap; self.lowercase = lowercase; self.language = language
    }

    public static let `default` = CaptionOptions()
}

/// Groups timed words into 1–3 word caption cards. Deterministic.
///
/// Punctuation-only words ("-", "…", "?") never start or count toward a card: they extend the end of the
/// open card (or the previous card) and, if they end a sentence, close it.
///
/// Japanese, Chinese and Thai words are short pieces of text without spaces: there the room on the line decides, not the number of
/// words, and a card never begins with a piece that leans on the word before it.
public enum CaptionGrouper {
    static let sentenceEnders = TextPieces.sentenceEnders

    public static func group(_ words: [Word], options: CaptionOptions = .default) -> [CaptionCard] {
        var cards: [CaptionCard] = []
        var current: [Int] = []
        /// End of the open card, extended by trailing punctuation-only words.
        var currentEnd = 0.0

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            var text = TextPieces.join(current.map { words[$0].text.trimmingCharacters(in: .whitespaces) })
            while let c = text.last, sentenceEnders.contains(c) { text.removeLast() }
            text = text.trimmingCharacters(in: .whitespaces)
            // Cards leave out the closing mark, so the Spanish opening one goes too.
            text.removeAll { TextPieces.openingMarks.contains($0) }
            if options.lowercase { text = options.language.lowercased(text) }
            cards.append(
                CaptionCard(text: text, start: words[first].start, end: max(words[last].end, currentEnd), firstWord: first, lastWord: last))
            current = []
        }

        for (i, word) in words.enumerated() {
            let text = word.text.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            if TextNormalizer.normalize(text).isEmpty, TimelineBuilder.isPunctuationOnly(text) {
                // From another clip: it says nothing about the card before it.
                if let before = current.last ?? cards.last?.lastWord,
                   word.source != words[before].source || word.start < words[before].start { flush(); continue }
                // Punctuation only: attach to the open card, else to the previous one; never start a card.
                if !current.isEmpty {
                    currentEnd = max(currentEnd, word.end)
                    if text.contains(where: sentenceEnders.contains) { flush() }
                } else if let k = cards.indices.last {
                    cards[k].end = max(cards[k].end, word.end)
                }
                continue
            }
            if let prev = current.last {
                let gap = word.start - max(words[prev].end, currentEnd)
                // Trailing sentence punctuation is removed from the card, so it doesn't count.
                let visible = text.count - text.reversed().prefix(while: { sentenceEnders.contains($0) }).count
                let spoken = words[prev].text.trimmingCharacters(in: .whitespaces)
                let unspaced = !TextPieces.needsSpace(spoken, text)
                let length = unspaced || TextPieces.hasUnspaced(text)
                    ? TextPieces.width(TextPieces.join(current.map { words[$0].text.trimmingCharacters(in: .whitespaces) } + [String(text.prefix(visible))]))
                    : current.reduce(0) { $0 + TextPieces.width(words[$1].text.trimmingCharacters(in: .whitespaces)) + 1 } + visible
                let full = !(unspaced && options.maxWords > 1) && current.count >= options.maxWords
                // Words from another clip, or from earlier in the same one, are never neighbours on screen.
                let jumps = word.source != words[prev].source || word.start < words[prev].start
                if jumps || gap > options.splitGap {
                    flush()
                } else if full || length > options.maxChars {
                    // "飛行機 | は" becomes "飛行 | 機は": the new card begins with a word.
                    var from = current.count, next = text
                    func leans(_ i: Int) -> Bool {
                        // 飛行 | 機: the last character of a word that was cut in two.
                        let before = words[current[i - 1]].text.trimmingCharacters(in: .whitespaces)
                        return TextPieces.clings(next) || options.language.base == "ja" && next.filter(\.isLetter).count == 1 && before.last.map(TextPieces.isHan) == true
                            && next.first.map(TextPieces.isHan) == true
                    }
                    while options.maxWords > 1, from > 1, leans(from) {
                        from -= 1
                        next = words[current[from]].text.trimmingCharacters(in: .whitespaces)
                    }
                    let carried = TextPieces.clings(next) ? [] : Array(current[from...])
                    if let first = carried.first {
                        current.removeLast(carried.count)
                        currentEnd = min(currentEnd, words[first].start)
                    }
                    flush()
                    current = carried
                    if let last = carried.last { currentEnd = words[last].end }
                }
            }
            if current.isEmpty { currentEnd = word.end }
            current.append(i)
            currentEnd = max(currentEnd, word.end)
            if let c = text.last, sentenceEnders.contains(c) { flush() }
        }
        flush()

        for k in cards.indices.dropLast() {
            let gap = cards[k + 1].start - cards[k].end
            let sameClip = cards[k].lastWord.flatMap { a in cards[k + 1].firstWord.map { words[a].source == words[$0].source } } ?? true
            if sameClip, gap > 0, gap < options.closeGap { cards[k].end = cards[k + 1].start }
        }
        return cards
    }
}

extension CaptionOptions {
    /// The grouping a caption style asks for.
    public init(style: CaptionStyle, language: SpeechLanguage = .english) {
        self.init(maxWords: style.maxWords, maxChars: style.maxChars, lowercase: style.lowercase, language: language)
    }
}
