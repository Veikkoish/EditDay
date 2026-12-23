import Foundation

/// Speech recognition writes sentences nobody said ("Thank you.", "Let's start.") when a stretch of the recording is quiet.
public enum InventedSpeech {
    /// Sound right beside a sentence means that it may only be timed a little wrong.
    static let margin = 0.3
    /// A single word is easily timed wrong, so it needs more silence around it.
    static let wordMargin = 1.0
    static let quiet = 0.9

    /// `words` without the sentences that sit entirely in silence.
    public static func removing(from words: [Word], silences: [ClosedRange<Double>], duration: Double) -> [Word] {
        let silences = silences.sorted { $0.lowerBound < $1.lowerBound }
        var kept: [Word] = [], sentence: [Word] = []
        func close() {
            defer { sentence = [] }
            guard let first = sentence.first, let last = sentence.last, last.end >= first.start else { return kept += sentence }
            let margin = sentence.count > 1 ? margin : wordMargin
            // Times can run past the end of the recording.
            let low = min(max(0, first.start - margin), max(0, duration - margin))
            let around = low...max(low, min(last.end + margin, duration))
            if Roughcut.coverage(around, by: silences) < quiet { kept += sentence }
        }
        for word in words {
            if let last = sentence.last, word.start - last.end > 1 || RetakeDetector.endsSentence(last.text) { close() }
            sentence.append(word)
        }
        close()
        return kept
    }
}
