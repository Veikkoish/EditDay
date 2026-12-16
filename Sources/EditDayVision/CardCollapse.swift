import EditDayCore
import Foundation

/// One OCR'd frame: time in seconds and the raw recognized text ("" when nothing in the band).
public struct OCRFrame: Sendable, Equatable {
    public var time: Double
    public var text: String
    public init(time: Double, text: String) { self.time = time; self.text = text }
}

public enum CardCollapse {
    /// Comparison key: lowercase, letters/digits/apostrophes/hyphens only, single spaces.
    public static func key(_ s: String) -> String {
        let kept = s.lowercased().unicodeScalars.map { sc -> Character in
            if CharacterSet.alphanumerics.contains(sc) || sc == "'" || sc == "’" || sc == "-" { return Character(sc) }
            return " "
        }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Collapses per-frame texts into cards. Frames must be sorted by time with a constant step `dt`.
    /// A single differing frame (non-empty or empty, e.g. a failed decode) between two identical non-empty texts is
    /// treated as an OCR glitch and bridged. Longer runs of empty frames end a card. A card ends at its last frame time + `dt`.
    public static func collapse(frames: [OCRFrame], dt: Double) -> [CaptionCard] {
        var keys = frames.map { key($0.text) }
        if keys.count >= 3 {
            for i in 1..<(keys.count - 1) where !keys[i - 1].isEmpty
                && keys[i - 1] == keys[i + 1] && keys[i] != keys[i - 1] {
                keys[i] = keys[i - 1]
            }
        }
        var cards: [CaptionCard] = []
        var i = 0
        while i < frames.count {
            if keys[i].isEmpty { i += 1; continue }
            var j = i
            while j + 1 < frames.count, keys[j + 1] == keys[i] { j += 1 }
            // Most common raw text in the run (keeps the original casing).
            var counts: [String: Int] = [:]
            for k in i...j { counts[frames[k].text.trimmingCharacters(in: .whitespaces), default: 0] += 1 }
            let best = counts.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key ?? keys[i]
            cards.append(CaptionCard(text: best, start: round2(frames[i].time), end: round2(frames[j].time + dt)))
            i = j + 1
        }
        return cards
    }

    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
}
