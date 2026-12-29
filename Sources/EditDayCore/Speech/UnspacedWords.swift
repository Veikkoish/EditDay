import Foundation

/// Words of a recording in a language that puts no spaces between them. Engines give such text as pieces that follow no word (a syllable,
/// two characters and a half, a whole sentence), so the text is put together first and cut into words after.
public enum UnspacedWords {
    public struct Piece: Sendable, Equatable {
        public var text: String
        public var start: Double
        public var end: Double
        public var confidence: Double?
        public init(text: String, start: Double, end: Double, confidence: Double? = nil) {
            self.text = text; self.start = start; self.end = end; self.confidence = confidence
        }
    }

    /// Shortest a word is made.
    static let shortest = 0.04

    /// `pieces` in order, together one stretch of speech. A piece shares its time out by character.
    public static func words(from pieces: [Piece]) -> [Word] {
        struct Place { var start: Double, end: Double, confidence: Double? }
        var text = "", places: [Place] = []
        for piece in pieces {
            let before = text.count
            text += piece.text
            // A mark can join the character before it, so count what was really added.
            let count = text.count - before
            for i in 0..<max(0, count) {
                let step = (piece.end - piece.start) / Double(count)
                places.append(Place(start: piece.start + step * Double(i), end: piece.start + step * Double(i + 1), confidence: piece.confidence))
            }
        }
        let letters = Array(text)
        guard places.count == letters.count else { return [] }
        var out: [Word] = [], at = 0, index = text.startIndex
        for range in TextPieces.ranges(text) {
            at += text.distance(from: index, to: range.lowerBound)
            let count = text.distance(from: range.lowerBound, to: range.upperBound)
            defer { at += count; index = range.upperBound }
            let said = (at..<at + count).filter { TextNormalizer.isWordChar(letters[$0]) }
            guard let first = said.first, let last = said.last else {
                // Punctuation by itself.
                if let i = out.indices.last { out[i].text += text[range] }
                continue
            }
            let heard = said.compactMap { places[$0].confidence }
            let start = places[first].start
            out.append(Word(text: String(text[range]), start: millis(start), end: millis(max(places[last].end, start + shortest)),
                            confidence: heard.isEmpty ? nil : heard.reduce(0, +) / Double(heard.count)))
        }
        return out
    }

    private static func millis(_ seconds: Double) -> Double { (seconds * 1000).rounded() / 1000 }
}
