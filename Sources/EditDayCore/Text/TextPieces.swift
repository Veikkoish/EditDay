import Foundation

/// Where words end in text of any script, and how words go together again. The characters decide, not a language, so typed, translated and
/// mixed text come out right. Text with spaces between its words is split at them and nowhere else.
public enum TextPieces {
    /// "a b" → a, b. "今日は小さな飛行機。" → 今日, は, 小さな, 飛行機。 Punctuation stays with its word.
    public static func split(_ text: String) -> [String] { ranges(text).map { String(text[$0]) } }

    public static func ranges(_ text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard let from = text[i...].firstIndex(where: { !$0.isWhitespace }) else { break }
            let to = text[from...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            if text[from..<to].contains(where: isUnspaced) { out += words(in: text, from..<to) } else { out.append(from..<to) }
            i = to
        }
        return out
    }

    /// Words with a space between them, except where the script has none.
    public static func join<S: StringProtocol>(_ words: some Sequence<S>) -> String {
        words.reduce(into: "") { text, word in
            guard !word.isEmpty else { return }
            if needsSpace(text, word) { text += " " }
            text += word
        }
    }

    public static func needsSpace(_ before: String, _ after: some StringProtocol) -> Bool {
        guard let a = before.last, let b = after.first else { return false }
        if isIdeographic(a) || isIdeographic(b) { return false }
        return !(isSoutheastAsian(a) && isSoutheastAsian(b))
    }

    /// Whether any of it is written without spaces.
    public static func hasUnspaced(_ text: String) -> Bool { text.contains(where: isUnspaced) }
    /// Whether any of it runs from right to left.
    public static func hasRightToLeft(_ text: String) -> Bool { text.unicodeScalars.contains(where: isRightToLeft) }

    /// Whether its first letter runs from right to left.
    public static func startsRightToLeft(_ text: String) -> Bool {
        text.unicodeScalars.first { $0.properties.isAlphabetic }.map(isRightToLeft) ?? false
    }

    /// Room a character takes on a line, in Latin letters: Chinese and Japanese ones are twice as wide, marks above or below take none.
    public static func width(_ text: some StringProtocol) -> Int { text.reduce(0) { $0 + (isIdeographic($1) ? 2 : 1) } }

    static func isUnspaced(_ c: Character) -> Bool { isIdeographic(c) || isSoutheastAsian(c) }

    /// Han, kana, their punctuation and full-width forms. Korean is written with spaces.
    static func isIdeographic(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value, v >= 0x2E80 else { return false }
        switch v {
        case 0x2E80...0x312F, 0x3190...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF: return true
        default: return false
        }
    }

    static func isHan(_ c: Character) -> Bool { c.unicodeScalars.first?.properties.isIdeographic == true }

    /// Thai, Lao, Tibetan, Burmese and Khmer.
    static func isSoutheastAsian(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x0E00...0x0FFF).contains(v) || (0x1000...0x109F).contains(v) || (0x1780...0x17FF).contains(v)
    }

    static func isRightToLeft(_ s: Unicode.Scalar) -> Bool {
        (0x0590...0x08FF).contains(s.value) || (0xFB1D...0xFDFF).contains(s.value) || (0xFE70...0xFEFE).contains(s.value)
    }

    /// End a sentence, in any script.
    public static let sentenceEnders: Set<Character> = [".", "?", "!", "…", "。", "！", "？", "．", "؟", "۔", "।"]
    static let openingMarks: Set<Character> = ["¿", "¡"]
    /// Stop inside one: commas, dashes and colons.
    static let breaks: Set<Character> = [",", "-", "—", "–", ";", ":", "、", "，", "；", "：", "،", "؛"]

    /// Japanese and Chinese pieces that lean on the word before them ("は", "ます", "了"): one caption word with it, and no caption
    /// begins with them.
    static func clings(_ piece: String) -> Bool {
        let letters = piece.filter { $0.isLetter }
        guard let first = letters.first, isIdeographic(first) else { return false }
        if letters.count == 1, "了的吗嗎呢吧啊着過过们們嘛呀啦".contains(first) { return true }
        if "っゃゅょぁぃぅぇぉーんゝ".contains(first) { return true }
        return letters.count <= 2 && letters.allSatisfy { ("\u{3041}"..."\u{3096}").contains($0) } && !freestanding.contains(letters)
    }

    /// Short words in the same letters that begin something.
    private static let freestanding: Set<String> = [
        "もう", "いま", "まだ", "また", "この", "その", "あの", "どの", "ここ", "そこ", "どこ", "なに",
        "なぜ", "いつ", "はい", "ええ", "でも", "これ", "それ", "あれ", "どれ", "ねえ", "さあ", "まず",
        "すぐ", "よく", "とき", "こと", "もの", "ある", "いる", "する", "なる",
    ]

    /// Opens a phrase, so it belongs to the word after it.
    public static func opens(_ c: Character) -> Bool { "「『（《〈【〔“‘«„‚¿¡([{".contains(c) }

    private static let cache = Cache()

    /// `chunk` holds no spaces. Between two words lies punctuation: opening marks go with the next word, the rest with the one before.
    private static func words(in text: String, _ chunk: Range<String.Index>) -> [Range<String.Index>] {
        let part = String(text[chunk])
        let ends = cache.value(part) {
            var starts: [Int] = []
            part.enumerateSubstrings(in: part.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
                var start = range.lowerBound
                while start > part.startIndex, opens(part[part.index(before: start)]) { start = part.index(before: start) }
                starts.append(part.distance(from: part.startIndex, to: start))
            }
            // What stands before the first word goes with it.
            return Array(starts.dropFirst()) + [part.count]
        }
        var out: [Range<String.Index>] = [], from = chunk.lowerBound, at = 0
        for end in ends where end > at {
            let to = text.index(from, offsetBy: end - at)
            out.append(from..<to)
            (from, at) = (to, end)
        }
        return out
    }

    /// Finding words takes a dictionary, and captions ask for the same few texts at every frame.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [String: [Int]] = [:]

        func value(_ text: String, _ make: () -> [Int]) -> [Int] {
            if let found = lock.withLock({ known[text] }) { return found }
            let made = make()
            lock.withLock {
                if known.count > 4000 { known = [:] }
                known[text] = made
            }
            return made
        }
    }
}
