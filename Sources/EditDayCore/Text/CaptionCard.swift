import Foundation

/// One on-screen caption card (1–3 words). Times in seconds on the same clock as the words it groups.
/// `firstWord`/`lastWord` index into the transcript's `words` (nil for reference cards from OCR).
public struct CaptionCard: Codable, Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    public var firstWord: Int?
    public var lastWord: Int?

    public init(text: String, start: Double, end: Double, firstWord: Int? = nil, lastWord: Int? = nil) {
        self.text = text; self.start = start; self.end = end; self.firstWord = firstWord; self.lastWord = lastWord
    }
}

extension CaptionCard {
    public var originKey: String { "\(start.bitPattern)-\(end.bitPattern)" }
}
