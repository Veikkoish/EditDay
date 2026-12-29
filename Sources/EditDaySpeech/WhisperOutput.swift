import EditDayCore
import Foundation

/// whisper-cli `-ojf` (output-json-full) document, the parts we use.
struct WhisperOutput: Decodable, Sendable {
    struct Offsets: Decodable, Sendable {
        /// Milliseconds.
        var from: Int
        var to: Int
    }

    struct Token: Decodable, Sendable {
        var text: String
        var offsets: Offsets?
        var p: Double?
        /// DTW token timestamp in centiseconds; -1 when DTW was not run.
        var t_dtw: Int?
    }

    struct Segment: Decodable, Sendable {
        var text: String?
        var offsets: Offsets?
        var tokens: [Token]?
    }

    struct Result: Decodable, Sendable { var language: String? }

    var transcription: [Segment]
    /// The language spoken, also when it was detected.
    var result: Result?
}

/// How word times are derived from whisper tokens.
public enum WhisperTiming: String, Sendable, CaseIterable {
    /// Token `offsets` (whisper's timestamp-token interpolation; same granularity as `-ml 1 -sow`).
    case tokenOffsets
    /// DTW cross-attention alignment (`-dtw <preset>`, needs `-nfa`): token start = `t_dtw` minus
    /// `dtwLead`, end = next token's start capped at start + the token's offsets duration.
    case dtw
}

enum WhisperParser {
    /// `t_dtw` lands ~0.1 s after the audible onset on the SIM bake-off (measured against silence gaps).
    static let dtwLead = 0.12
    /// Minimum duration given to a DTW-timed token.
    static let dtwMinDuration = 0.1

    /// Parses `-ojf` JSON into words. Throws DecodingError on malformed JSON.
    static func words(fromJSON data: Data, timing: WhisperTiming, language: SpeechLanguage = .english) throws -> [Word] {
        let segments = try document(data).transcription.map { $0.tokens ?? [] }
        return language.writesSpaces ? mergeSegments(segments, timing: timing, language: language) : unspacedWords(segments, timing: timing)
    }

    /// The parsed file. Whisper's tokens are bytes, and one letter can be split over two of them ("飛" is often three): such a file is not
    /// valid text. Its tokens are then put together until they hold whole letters.
    static func document(_ data: Data) throws -> WhisperOutput {
        if String(data: data, encoding: .utf8) != nil { return try JSONDecoder().decode(WhisperOutput.self, from: data) }
        // One character per byte, so that every byte can be had back.
        let bytes = Data((String(data: data, encoding: .isoLatin1) ?? "").utf8)
        var doc = try JSONDecoder().decode(WhisperOutput.self, from: bytes)
        func raw(_ text: String) -> Data { text.data(using: .isoLatin1) ?? Data(text.utf8) }
        for s in doc.transcription.indices {
            doc.transcription[s].text = doc.transcription[s].text.map { String(decoding: raw($0), as: UTF8.self) }
            guard let tokens = doc.transcription[s].tokens else { continue }
            var whole: [WhisperOutput.Token] = [], open: (token: WhisperOutput.Token, bytes: Data)?
            for token in tokens {
                var next = open ?? (token, Data())
                next.bytes += raw(token.text)
                if open != nil, let end = token.offsets?.to { next.token.offsets?.to = end }
                if let text = String(data: next.bytes, encoding: .utf8) {
                    next.token.text = text
                    whole.append(next.token)
                    open = nil
                } else { open = next }
            }
            if var left = open {
                left.token.text = String(decoding: left.bytes, as: UTF8.self).replacingOccurrences(of: "\u{FFFD}", with: "")
                whole.append(left.token)
            }
            doc.transcription[s].tokens = whole
        }
        return doc
    }

    /// Japanese, Chinese, Thai: a segment is one stretch of text, cut into words afterwards.
    static func unspacedWords(_ segments: [[WhisperOutput.Token]], timing: WhisperTiming) -> [Word] {
        let segs = segments.map { $0.filter { !isSpecial($0.text) && !$0.text.isEmpty } }
        let flat = segs.flatMap { $0 }
        var index = 0
        return segs.flatMap { seg in
            let pieces = seg.map { token in
                defer { index += 1 }
                let (start, end) = times(of: index, in: flat, timing: timing)
                return UnspacedWords.Piece(text: token.text, start: start, end: end, confidence: token.p)
            }
            return UnspacedWords.words(from: pieces)
        }
    }

    /// Special tokens such as `[_BEG_]`, `[_TT_150]`, `<|endoftext|>`.
    static func isSpecial(_ text: String) -> Bool {
        (text.hasPrefix("[_") && text.hasSuffix("]")) || (text.hasPrefix("<|") && text.hasSuffix("|>"))
    }

    static func isPunctuationOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.unicodeScalars.allSatisfy {
            CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0)
        }
    }

    private struct Pending {
        var text: String
        var start: Double
        var end: Double
        var probs: [Double]
    }

    /// One segment's tokens merged into words (see `mergeSegments`).
    static func mergeTokens(_ tokens: [WhisperOutput.Token], timing: WhisperTiming) -> [Word] {
        mergeSegments([tokens], timing: timing)
    }

    /// Merges sub-word tokens into words: a token starting with a space (or the first token of a segment) begins
    /// a new word; other tokens continue it. Punctuation glued to a token is attached to the previous word without
    /// changing its timing; standalone dashes/ellipses are dropped. Token times use neighbours across segments.
    static func mergeSegments(_ segments: [[WhisperOutput.Token]], timing: WhisperTiming, language: SpeechLanguage = .english) -> [Word] {
        let segs = segments.map { $0.filter { !isSpecial($0.text) && !$0.text.isEmpty } }
        let flat = segs.flatMap { $0 }
        let times = flat.indices.map { self.times(of: $0, in: flat, timing: timing) }
        var words: [Word] = []
        var index = 0
        for seg in segs {
            var current: Pending?, opening = ""
            func flush() {
                guard let c = current else { return }
                let text = c.text.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    let conf = c.probs.isEmpty ? nil : c.probs.reduce(0, +) / Double(c.probs.count)
                    words.append(Word(text: text, start: c.start, end: max(c.end, c.start), confidence: conf))
                }
                current = nil
            }
            for token in seg {
                let (start, end) = times[index]
                index += 1
                let beginsWord = token.text.hasPrefix(" ")
                let trimmed = token.text.trimmingCharacters(in: .whitespaces)
                if beginsWord, !trimmed.isEmpty, trimmed.allSatisfy({ "-–—.…".contains($0) }) { continue }
                if !language.isEnglish, isPunctuationOnly(token.text) {
                    // "¿", "«": belongs to the word that follows, with or without a space between.
                    if trimmed.allSatisfy(TextPieces.opens) {
                        flush()
                        opening += trimmed
                        continue
                    }
                    // French writes "Quoi ?": the mark still belongs to the word.
                    if beginsWord {
                        if current != nil { current?.text += trimmed } else if let last = words.indices.last { words[last].text += trimmed }
                        continue
                    }
                }
                if !beginsWord, isPunctuationOnly(token.text) {
                    if current != nil {
                        current?.text += trimmed
                    } else if var last = words.popLast() {
                        last.text += trimmed
                        words.append(last)
                    }
                    continue
                }
                if beginsWord || current == nil {
                    flush()
                    current = Pending(text: opening.isEmpty ? token.text : opening + trimmed, start: start, end: end, probs: [])
                    opening = ""
                } else {
                    current?.text += token.text
                    if let prevEnd = current?.end { current?.end = max(prevEnd, end) }
                }
                if let p = token.p { current?.probs.append(p) }
            }
            flush()
        }
        return words
    }

    /// Start/end seconds of token `i` in the flattened (special-free) token list.
    static func times(of i: Int, in tokens: [WhisperOutput.Token], timing: WhisperTiming) -> (Double, Double) {
        let t = tokens[i]
        let offStart = Double(t.offsets?.from ?? 0) / 1000
        let offEnd = Double(t.offsets?.to ?? 0) / 1000
        guard timing == .dtw, let start = dtwStart(t) else { return (offStart, offEnd) }
        var end = start + max(offEnd - offStart, dtwMinDuration)
        if i + 1 < tokens.count, let next = dtwStart(tokens[i + 1]), next > start { end = min(end, next) }
        return (millis(start), millis(end))
    }

    private static func dtwStart(_ t: WhisperOutput.Token) -> Double? {
        guard let d = t.t_dtw, d >= 0 else { return nil }
        return max(0, Double(d) / 100 - dtwLead)
    }

    /// Rounds to whole milliseconds (keeps JSON free of float noise).
    static func millis(_ seconds: Double) -> Double { (seconds * 1000).rounded() / 1000 }

    /// Without speech in a recording Whisper can say its prompt back. Nothing was heard when that is the whole transcript.
    static func withoutEcho(_ words: [Word], of prompt: String) -> [Word] {
        func sentences(_ text: String) -> [String] {
            text.split(whereSeparator: { ".?!。？！؟".contains($0) }).map { part in
                part.split(separator: " ").map { TextNormalizer.normalize(String($0)) }.filter { !$0.isEmpty }.joined(separator: " ")
            }.filter { !$0.isEmpty }
        }
        let said = sentences(TextPieces.join(words.map(\.text))), hint = Set(sentences(prompt))
        return said.allSatisfy(hint.contains) ? [] : words
    }
}
