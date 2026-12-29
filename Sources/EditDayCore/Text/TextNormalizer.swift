import Foundation

/// Canonical word form used by WER, script matching and transcript correction.
///
/// Lowercases, unifies apostrophes (’ → '), treats em/en dashes and ellipses as separators,
/// rewrites superscript digits as `^digits` ("2¹²⁸" → "2^128"), strips punctuation but keeps
/// inner apostrophes/hyphens ("it's", "one-way") and inner `.`/`,` between digits ("3.4").
public enum TextNormalizer {
    /// One surface chunk and its normalized form (used to map script tokens back to their written form).
    public struct Token: Sendable, Equatable {
        /// The written form with outer punctuation trimmed (original case).
        public var surface: String
        /// The normalized form.
        public var norm: String
        public init(surface: String, norm: String) { self.surface = surface; self.norm = norm }
    }

    /// Normalized form of one word. Words that contain separators normalize to space-joined tokens;
    /// pure punctuation normalizes to "".
    public static func normalize(_ word: String) -> String {
        tokens(word).joined(separator: " ")
    }

    /// Normalized tokens of free text.
    public static func tokens(_ text: String) -> [String] {
        surfaceTokens(text).map(\.norm)
    }

    /// Tokens with their written surface form preserved.
    public static func surfaceTokens(_ text: String) -> [Token] {
        var result: [Token] = []
        for chunk in chunks(text) {
            let norms = normalizedPieces(chunk)
            if norms.count == 1 {
                result.append(Token(surface: trimOuterPunctuation(chunk), norm: norms[0]))
            } else {
                result.append(contentsOf: norms.map { Token(surface: $0, norm: $0) })
            }
        }
        return result
    }

    // MARK: - Internals

    static let separators: Set<Character> = ["—", "–", "―", "…"]
    static let apostrophes: Set<Character> = ["’", "‘", "ʼ", "`", "´"]
    static let superscripts: [Character: Character] = [
        "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9",
    ]

    /// Splits on whitespace, dashes and ellipses, and between words that have no space between them.
    static func chunks(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in text {
            if ch.isWhitespace || separators.contains(ch) {
                if !current.isEmpty { out.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { out.append(current) }
        // A Japanese line is one chunk of many words.
        return out.flatMap { TextPieces.hasUnspaced($0) ? TextPieces.split($0) : [$0] }
    }

    /// Normalizes one whitespace-free chunk into zero or more tokens.
    static func normalizedPieces(_ chunk: String) -> [String] {
        // Map characters: apostrophes, superscripts (with `^` prefix at the start of a run).
        var mapped: [Character] = []
        var inSuperscript = false
        for ch in chunk {
            if let digit = superscripts[ch] {
                if !inSuperscript { mapped.append("^") }
                mapped.append(digit)
                inSuperscript = true
                continue
            }
            inSuperscript = false
            if apostrophes.contains(ch) {
                mapped.append("'")
            } else {
                mapped.append(contentsOf: Array(String(ch).lowercased()))
            }
        }
        var pieces: [String] = []
        var current: [Character] = []
        func flush() {
            while let last = current.last, isConnector(last) { current.removeLast() }
            while let first = current.first, isConnector(first) { current.removeFirst() }
            if !current.isEmpty { pieces.append(String(current)) }
            current = []
        }
        for (i, ch) in mapped.enumerated() {
            if isWordChar(ch) {
                current.append(ch)
                continue
            }
            let prev = i > 0 ? mapped[i - 1] : " "
            let next = i + 1 < mapped.count ? mapped[i + 1] : " "
            let keep: Bool
            switch ch {
            case "'", "-": keep = isWordChar(prev) && isWordChar(next)
            case ".", ",": keep = prev.isNumber && next.isNumber
            default: keep = false
            }
            if keep { current.append(ch) } else { flush() }
        }
        flush()
        return pieces
    }

    static func isWordChar(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || ch == "^" }
    static func isConnector(_ ch: Character) -> Bool { ch == "'" || ch == "-" || ch == "." || ch == "," }

    /// Trims leading/trailing characters that are not letters, digits or superscripts.
    static func trimOuterPunctuation(_ s: String) -> String {
        let keep: (Character) -> Bool = { $0.isLetter || $0.isNumber || superscripts[$0] != nil }
        guard let first = s.firstIndex(where: keep), let last = s.lastIndex(where: keep) else { return "" }
        return String(s[first...last])
    }
}
