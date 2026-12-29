import Foundation

/// One word of a caption as shown, with the time it is said.
public struct CaptionWord: Sendable, Hashable {
    /// Which pieces of the text (`TextPieces`) it covers: usually one; a lone "–", or a "は", belongs to the word before it.
    public var pieces: Range<Int>
    public var text: String
    /// Output seconds. The word is the spoken one from here until the next begins.
    public var start: Double
    public var isKeyword: Bool
    /// Transcript word it was heard as, nil for a word that was typed.
    var heard: Int?

    public init(pieces: Range<Int>, text: String, start: Double, isKeyword: Bool = false) {
        self.pieces = pieces; self.text = text; self.start = start; self.isKeyword = isKeyword
    }
}

/// Matches the words a caption shows to the words that were heard. Pure.
///
/// The two differ after a correction, an edited text, or because of punctuation. Words that are the same keep their time; between
/// them, the same number of words pair up in order, otherwise the first ones; what is left shares the time around it by length. A caption without any
/// known times spreads its words over its length. The first word always begins with the caption.
public enum CaptionWords {
    /// Words closer together than this share their time instead.
    static let shortest = 0.02

    public static func timed(_ caption: RenderTimeline.Caption) -> [CaptionWord] {
        timed(caption.text, start: caption.start, end: caption.end, tokens: caption.tokens ?? [])
    }

    /// The tokens of `text` typed over `caption`: same times and marks where the words are the same.
    static func aligned(_ text: String, to caption: RenderTimeline.Caption) -> [RenderTimeline.Caption.Token]? {
        let words = timed(text, start: caption.start, end: caption.end, tokens: caption.tokens ?? [])
        return words.isEmpty ? nil : words.map { .init(text: $0.text, start: $0.start, keyword: $0.isKeyword ? true : nil, word: $0.heard) }
    }

    static func timed(_ text: String, start: Double, end: Double, tokens: [RenderTimeline.Caption.Token]) -> [CaptionWord] {
        var words = shown(text, start: start)
        guard !words.isEmpty else { return [] }
        if TextPieces.hasUnspaced(text), let exact = placed(words, start: start, end: end, tokens: tokens) { return exact }
        let heard = heard(tokens, end: end)
        var anchors = [(index: 0, time: start)]
        for (i, h) in match(words.map(\.text), heard.map(\.text)).enumerated() {
            guard let h else { continue }
            words[i].isKeyword = heard[h].keyword == true
            words[i].heard = heard[h].word
            guard let last = anchors.last, i > last.index else { continue }
            let time = heard[h].start
            // Said before a trimmed caption begins: it is there from the start.
            if last.time == start, time < start - shortest { anchors.append((i, start)); continue }
            guard time >= last.time + shortest * Double(i - last.index), time <= end - shortest * Double(words.count - i) else { continue }
            anchors.append((i, time))
        }
        anchors.append((words.count, end))
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            let lengths = words[a.index..<b.index].map { Double($0.text.count) }, all = lengths.reduce(0, +)
            var before = 0.0
            for (i, length) in zip(a.index..<b.index, lengths) {
                words[i].start = a.time + max(0, b.time - a.time) * before / max(1, all)
                before += length
            }
        }
        return words
    }

    /// The same letters as were heard, but cut into words at other places, as happens without spaces: every word begins where its first letter was said.
    private static func placed(_ words: [CaptionWord], start: Double, end: Double, tokens: [RenderTimeline.Caption.Token]) -> [CaptionWord]? {
        func letters(_ text: String) -> [Character] { Array(text.lowercased().filter { TextNormalizer.isWordChar($0) }) }
        let said = tokens.map { letters($0.text) }
        guard said.flatMap(\.self) == words.flatMap({ letters($0.text) }) else { return nil }
        /// Token of each letter, and how far into it.
        let places = said.enumerated().flatMap { t, letters in letters.indices.map { (token: t, part: Double($0) / Double(letters.count)) } }
        var words = words, at = 0
        for i in words.indices {
            let count = letters(words[i].text).count
            guard places.indices.contains(at) else { return nil }
            let place = places[at], token = tokens[place.token], next = place.token + 1 < tokens.count ? tokens[place.token + 1].start : end
            let time = token.start + max(0, next - token.start) * place.part
            words[i].start = i == 0 ? start : min(max(time, words[i - 1].start), end)
            words[i].heard = token.word
            words[i].isKeyword = places[at..<min(places.count, at + max(1, count))].contains { tokens[$0.token].keyword == true }
            at += count
        }
        return words
    }

    static func shown(_ text: String, start: Double) -> [CaptionWord] {
        let pieces = TextPieces.split(text)
        var words: [CaptionWord] = [], from = 0
        for (i, piece) in pieces.enumerated() {
            if TimelineBuilder.isPunctuationOnly(piece) || (!words.isEmpty && TextPieces.clings(piece)) {
                // Joins the word before it; before the first word, the one after.
                if let last = words.indices.last {
                    words[last].pieces = words[last].pieces.lowerBound..<(i + 1)
                    words[last].text = TextPieces.join([words[last].text, piece])
                    from = i + 1
                }
                continue
            }
            words.append(CaptionWord(pieces: from..<(i + 1), text: TextPieces.join(pieces[from...i]), start: start))
            from = i + 1
        }
        return words.isEmpty && !pieces.isEmpty ? [CaptionWord(pieces: 0..<pieces.count, text: text, start: start)] : words
    }

    /// One token can hold several words after a correction ("New York"): they share its time.
    private static func heard(_ tokens: [RenderTimeline.Caption.Token], end: Double) -> [RenderTimeline.Caption.Token] {
        tokens.enumerated().flatMap { i, token -> [RenderTimeline.Caption.Token] in
            let parts = TextPieces.split(token.text).filter { !TimelineBuilder.isPunctuationOnly($0) }
            let next = i + 1 < tokens.count ? tokens[i + 1].start : end
            let all = Double(max(1, parts.reduce(0) { $0 + $1.count }))
            var before = 0.0
            return parts.map { part in
                defer { before += Double(part.count) }
                var piece = token.at(token.start + max(0, next - token.start) * before / all)
                piece.text = part
                return piece
            }
        }
    }

    /// For each shown word the heard one it stands for: equal words in order first. What lies between them pairs up when the counts agree,
    /// else only its first word does ("notebook" for "note book", "New York" for "Newark").
    static func match(_ shown: [String], _ heard: [String]) -> [Int?] {
        let a = shown.map(TextNormalizer.normalize), b = heard.map(TextNormalizer.normalize)
        var longest = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() {
            for j in b.indices.reversed() {
                longest[i][j] = a[i] == b[j] ? longest[i + 1][j + 1] + 1 : max(longest[i + 1][j], longest[i][j + 1])
            }
        }
        var out = [Int?](repeating: nil, count: a.count), i = 0, j = 0, gap = (0, 0)
        func pair(_ i: Int, _ j: Int) {
            let typed = i - gap.0, heard = j - gap.1
            for k in 0..<(typed == heard ? typed : min(typed, heard, 1)) { out[gap.0 + k] = gap.1 + k }
        }
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                pair(i, j)
                out[i] = j
                (i, j) = (i + 1, j + 1)
                gap = (i, j)
            } else if longest[i + 1][j] >= longest[i][j + 1] { i += 1 } else { j += 1 }
        }
        pair(a.count, b.count)
        return out
    }
}

extension RenderTimeline.Caption.Token {
    func at(_ time: Double) -> Self {
        var token = self
        token.start = time
        return token
    }
}
