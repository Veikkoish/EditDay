import EditDayCore
import Foundation

public struct CardStats: Codable, Sendable, Equatable {
    public var cards: Int
    public var meanWords: Double
    /// Counts of cards with 1, 2, 3, 4+ words.
    public var histogram: [Int]
    /// Share of cards with more than 3 words or more than 14 characters.
    public var oversizeShare: Double
}

public struct CaptionReport: Codable, Sendable, Equatable {
    public var reference: CardStats
    public var ours: CardStats
    public var boundaryPrecision: Double
    public var boundaryRecall: Double
    public var boundaryF1: Double
    public var refBoundaries: Int
    public var ourBoundaries: Int
    public var matchedBoundaries: Int
}

public enum CaptionMetrics {
    public static func compute(reference: [CaptionCard], ours: [CaptionCard], ourWords: [Word],
                               normalize: @Sendable (String) -> String = { TextNormalizer.normalize($0) }) -> CaptionReport {
        // Our tokens with the index of the word they came from.
        var hyp: [String] = [], hypWord: [Int] = []
        for (i, w) in ourWords.enumerated() {
            for t in Normalize.tokens([w.text], normalize) { hyp.append(t); hypWord.append(i) }
        }
        // Reference tokens with their card index.
        var ref: [String] = [], refCard: [Int] = []
        for (c, card) in reference.enumerated() {
            for t in Normalize.tokens([card.text], normalize) { ref.append(t); refCard.append(c) }
        }
        // Word index (in ourWords) after which each reference card ends.
        var cardEnd: [Int: Int] = [:]
        var lastHyp = -1
        for step in Alignment.align(ref, hyp) {
            if let h = step.hyp { lastHyp = h }
            if let r = step.ref {
                let pos = step.hyp ?? lastHyp
                cardEnd[refCard[r]] = pos >= 0 ? hypWord[pos] : -1
            }
        }
        let lastCard = refCard.last
        let refB = Set(cardEnd.filter { $0.key != lastCard && $0.value >= 0 }.map(\.value))
        let lastOurs = ours.indices.last
        let ourB = Set(ours.enumerated().compactMap { $0.offset == lastOurs ? nil : $0.element.lastWord })
        let tp = refB.intersection(ourB).count
        let p = ourB.isEmpty ? 0 : Double(tp) / Double(ourB.count)
        let r = refB.isEmpty ? 0 : Double(tp) / Double(refB.count)
        let f1 = p + r == 0 ? 0 : 2 * p * r / (p + r)
        return CaptionReport(reference: stats(reference), ours: stats(ours), boundaryPrecision: p, boundaryRecall: r, boundaryF1: f1,
                             refBoundaries: refB.count, ourBoundaries: ourB.count, matchedBoundaries: tp)
    }

    static func wordCount(_ c: CaptionCard) -> Int {
        if let a = c.firstWord, let b = c.lastWord, b >= a { return b - a + 1 }
        return c.text.split(whereSeparator: \.isWhitespace).count
    }

    static func stats(_ cards: [CaptionCard]) -> CardStats {
        var hist = [0, 0, 0, 0], total = 0, over = 0
        for c in cards {
            let n = wordCount(c)
            total += n
            hist[min(max(n, 1), 4) - 1] += 1
            if n > 3 || c.text.count > 14 { over += 1 }
        }
        let k = Double(max(cards.count, 1))
        return CardStats(cards: cards.count, meanWords: cards.isEmpty ? 0 : Double(total) / k, histogram: hist,
                         oversizeShare: cards.isEmpty ? 0 : Double(over) / k)
    }
}
