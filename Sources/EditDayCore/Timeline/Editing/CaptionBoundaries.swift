import Foundation

/// Manual caption card splits and merges, applied on top of the grouped cards. Pure.
public enum CaptionBoundaries {
    public static let tolerance = 0.05

    /// Applies the boundaries in list order. A boundary that matches nothing is counted as orphaned;
    /// a split at what is already a card start is satisfied, not orphaned.
    public static func apply(_ b: [Captions.Boundary], to cards: [CaptionCard], words: [Word])
        -> (cards: [CaptionCard], orphaned: Int) {
        var out = cards
        var orphaned = 0
        for boundary in b {
            let starts = out.indices.filter { near(out[$0].start, boundary.at) }
            let start = starts.min { abs(out[$0].start - boundary.at) < abs(out[$1].start - boundary.at) }
            switch boundary.op {
            case .merge:
                guard let i = start, i > 0 else { orphaned += 1; continue }
                out.replaceSubrange((i - 1)...i, with: [merged(out[i - 1], out[i], words: words)])
            case .split:
                if start != nil { continue }
                guard let (card, word) = splitPoint(at: boundary.at, in: out, words: words),
                      let halves = split(out[card], beforeWord: word, words: words) else { orphaned += 1; continue }
                out.replaceSubrange(card...card, with: [halves.0, halves.1])
            }
        }
        return (out, orphaned)
    }

    /// Boundaries with a split of `cards[card]` before word index `beforeWord` (the first word of the new card).
    /// `cards` are the current cards, with `b` already applied. Nil if the word is not inside the card after its first word.
    public static func splitting(card: Int, beforeWord: Int, cards: [CaptionCard], words: [Word],
                                 in b: [Captions.Boundary]) -> [Captions.Boundary]? {
        guard cards.indices.contains(card), words.indices.contains(beforeWord),
              split(cards[card], beforeWord: beforeWord, words: words) != nil else { return nil }
        return adding(.split, at: words[beforeWord].start, to: b)
    }

    /// Boundaries with `cards[card]` and `cards[card + 1]` merged. Nil for the last card or a bad index.
    public static func merging(card: Int, cards: [CaptionCard], words: [Word],
                               in b: [Captions.Boundary]) -> [Captions.Boundary]? {
        guard cards.indices.contains(card), cards.indices.contains(card + 1) else { return nil }
        return adding(.merge, at: cards[card + 1].start, to: b)
    }

    static func adding(_ op: Captions.Boundary.Op, at: Double, to b: [Captions.Boundary]) -> [Captions.Boundary] {
        var out = b
        if let i = out.lastIndex(where: { $0.op != op && near($0.at, at) }) {
            out.remove(at: i)
        } else {
            out.append(Captions.Boundary(op: op, at: at))
        }
        return out
    }

    static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= tolerance + 1e-9 }

    static func splitPoint(at: Double, in cards: [CaptionCard], words: [Word]) -> (card: Int, word: Int)? {
        var best: (card: Int, word: Int, distance: Double)?
        for (c, card) in cards.enumerated() {
            for w in TimelineBuilder.wordIndices(of: card, in: words).dropFirst() where near(words[w].start, at) {
                let d = abs(words[w].start - at)
                if let found = best, found.distance <= d { continue }
                best = (c, w, d)
            }
        }
        return best.map { ($0.card, $0.word) }
    }

    static func split(_ card: CaptionCard, beforeWord: Int, words: [Word]) -> (CaptionCard, CaptionCard)? {
        let idx = TimelineBuilder.wordIndices(of: card, in: words)
        guard let first = idx.first, let last = idx.last, beforeWord > first, beforeWord <= last else { return nil }
        func text(_ r: ClosedRange<Int>) -> String { words[r].map(\.text).joined(separator: " ") }
        return (CaptionCard(text: text(first...(beforeWord - 1)), start: card.start, end: words[beforeWord - 1].end,
                            firstWord: first, lastWord: beforeWord - 1),
                CaptionCard(text: text(beforeWord...last), start: words[beforeWord].start, end: card.end,
                            firstWord: beforeWord, lastWord: last))
    }

    static func merged(_ a: CaptionCard, _ b: CaptionCard, words: [Word]) -> CaptionCard {
        let idx = TimelineBuilder.wordIndices(of: a, in: words) + TimelineBuilder.wordIndices(of: b, in: words)
        return CaptionCard(text: [a.text, b.text].filter { !$0.isEmpty }.joined(separator: " "),
                           start: a.start, end: max(a.end, b.end), firstWord: idx.min(), lastWord: idx.max())
    }
}
