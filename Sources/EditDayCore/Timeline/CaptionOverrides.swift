import Foundation

/// Resolves `project.captions.overrides` against the grouped caption cards. Pure.
///
/// - With `start`: the override applies to the card whose `start` is nearest to it within `anchorTolerance`
///   (so it survives regrouping that shifts card indices); no card in that window = orphaned (not applied).
///   If it also has `end`, only cards ending within `endTolerance` of it qualify: a regrouped card with more or
///   fewer words is not the card that was edited. (Overrides saved before `end` existed match by start alone.)
/// - Without `start` (legacy): applies to `cards[card]` when that index exists.
/// - Later overrides for the same card win. Orphans are kept in the project but ignored.
///
/// `TimelineBuilder` shows the override text as typed (no style lowercasing). An empty text hides the card.
/// If cuts split the card into several runs, the text goes on the first run and the other runs are dropped.
public enum CaptionOverrides {
    public static let anchorTolerance = 0.25
    /// Tighter than `anchorTolerance`: a dropped or added trailing word can move the end by very little.
    public static let endTolerance = 0.08

    /// Card index → override text.
    public static func resolve(_ overrides: [Captions.Override], cards: [CaptionCard]) -> [Int: String] {
        var result: [Int: String] = [:]
        for o in overrides {
            if let index = cardIndex(of: o, in: cards) { result[index] = o.text }
        }
        return result
    }

    /// The card an override applies to, or nil (orphaned).
    public static func cardIndex(of override: Captions.Override, in cards: [CaptionCard]) -> Int? {
        if let start = override.start {
            let window = cards.indices.filter { i in
                guard abs(cards[i].start - start) <= anchorTolerance + 1e-9 else { return false }
                guard let end = override.end else { return true }
                return abs(cards[i].end - end) <= endTolerance + 1e-9
            }
            return window.min { abs(cards[$0].start - start) < abs(cards[$1].start - start) }
        }
        return cards.indices.contains(override.card) ? override.card : nil
    }

    /// Replaces any override that resolves to `card` with a new time-anchored one. Orphans are kept.
    /// Returns nil if `card` is not a valid index.
    public static func setting(
        _ text: String, card: Int, in overrides: [Captions.Override], cards: [CaptionCard]
    ) -> [Captions.Override]? {
        guard cards.indices.contains(card) else { return nil }
        var out = overrides.filter { cardIndex(of: $0, in: cards) != card }
        out.append(Captions.Override(card: card, text: text, start: cards[card].start,
                                     end: cards[card].end))
        return out
    }

    /// Removes every override that resolves to `card`.
    public static func clearing(card: Int, in overrides: [Captions.Override], cards: [CaptionCard]) -> [Captions.Override] {
        overrides.filter { cardIndex(of: $0, in: cards) != card }
    }
}
