import Foundation

/// Whisper sometimes writes half a minute of speech onto one instant, then hears the same part again with proper times.
public enum PiledUpWords {
    /// Nobody says this many words this close together (seconds from one start to the next).
    static let shortest = 4
    static let step = 0.05

    /// Removes words piled up on (nearly) one instant when the words after them say the same.
    public static func removing(from words: [Word]) -> [Word] {
        var out: [Word] = [], i = 0
        while i < words.count {
            var end = i + 1
            while end < words.count, words[end].start - words[end - 1].start < step { end += 1 }
            // The good copy can begin on the same instant; its first word is not part of the pile.
            if end - i > shortest, end < words.count, same(words[end - 1], words[i]), same(words[end], words[i + 1]) { end -= 1 }
            if end - i >= shortest, isRepeated(words[i..<end], by: words[end...]) { i = end } else {
                out.append(words[i])
                i += 1
            }
        }
        return out
    }

    private static func same(_ a: Word, _ b: Word) -> Bool {
        let text = TextNormalizer.normalize(a.text)
        return !text.isEmpty && text == TextNormalizer.normalize(b.text)
    }

    /// The first words of the pile come again, give or take how they were heard.
    private static func isRepeated(_ pile: ArraySlice<Word>, by next: ArraySlice<Word>) -> Bool {
        func tokens(_ words: ArraySlice<Word>) -> [String] { words.map { TextNormalizer.normalize($0.text) }.filter { !$0.isEmpty } }
        let said = tokens(pile.prefix(12)), again = tokens(next.prefix(18))
        return !said.isEmpty && Double(MissedSpeech.common(said, again)) >= 0.6 * Double(said.count)
    }
}
