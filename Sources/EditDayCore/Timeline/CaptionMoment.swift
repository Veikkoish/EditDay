import Foundation

/// One picture out of which an animated caption is drawn. The same part always looks the same, so it is drawn once and kept.
public struct CaptionPart: Sendable, Hashable {
    /// Words that show; the others leave their place empty.
    public var words: Range<Int>
    /// The word being said, when it stands out.
    public var spoken: Int?
    /// False for a word that comes in on its own, on top of the rest.
    public var isCard: Bool

    public init(words: Range<Int>, spoken: Int? = nil, isCard: Bool = true) {
        self.words = words; self.spoken = spoken; self.isCard = isCard
    }
}

/// What an animated caption shows at a moment: pictures from back to front, each scaled about its own center.
public enum CaptionMoment {
    /// Seconds. A word that is followed sooner comes in faster.
    static let wordPop = 0.12, cardPop = 0.15
    /// Never above full size, so a caption stays inside its safe zone. No fade: captions follow each other without a gap, and would flicker.
    static let smallest = 0.86

    public static func parts(_ words: [CaptionWord], start: Double, look: CaptionLook?, at time: Double) -> [(part: CaptionPart, scale: Double)] {
        let now = words.lastIndex { $0.start <= time } ?? 0
        let spoken = look?.highlight.isDrawn == true && !words.isEmpty ? now : nil
        guard look?.pop == .word, !words.isEmpty else {
            return [(CaptionPart(words: 0..<words.count, spoken: spoken), look?.pop == .card ? grown(time - start, cardPop) : 1)]
        }
        let next = now + 1 < words.count ? words[now + 1].start - words[now].start : .infinity
        let scale = grown(time - words[now].start, min(wordPop, next))
        guard scale < 1 else { return [(CaptionPart(words: 0..<(now + 1), spoken: spoken), 1)] }
        return [(CaptionPart(words: 0..<now), 1), (CaptionPart(words: now..<(now + 1), spoken: spoken, isCard: false), scale)]
    }

    private static func grown(_ since: Double, _ length: Double) -> Double {
        let left = 1 - min(1, max(0, since) / max(length, 1e-6))
        return left < 1e-6 ? 1 : 1 - (1 - smallest) * left * left * left
    }
}

extension RenderTimeline {
    /// The words of a caption that is drawn word by word; nil when it stands still in one color, which is drawn as ever.
    public func animatedWords(of caption: Caption) -> [CaptionWord]? {
        guard caption.continues == nil, captionLook != nil || caption.tokens?.contains(where: { $0.keyword == true }) == true else { return nil }
        let words = CaptionWords.timed(caption)
        return words.isEmpty ? nil : words
    }
}
