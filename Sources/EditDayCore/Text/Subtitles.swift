import Foundation

/// The captions as a subtitle file (SubRip `.srt`, or WebVTT `.vtt`, which can say its language) for YouTube and other players.
/// Cards of one to three words are joined into lines people can read: up to two lines of 42 characters, ending at a full stop or a pause.
public enum Subtitles {
    struct Line: Equatable { var text: String, start: Double, end: Double }

    static let lineLength = 42
    /// 16 Japanese or Chinese characters: they say more, and are read more slowly.
    static let wideLineLength = 32
    static let longest = 6.0
    static let pause = 0.7

    /// Nil without any captions.
    public static func srt(_ captions: [RenderTimeline.Caption]) -> String? {
        let lines = lines(captions)
        guard !lines.isEmpty else { return nil }
        return lines.enumerated().map { "\($0 + 1)\n\(time($1.start)) --> \(time($1.end))\n\(wrapped($1.text))\n" }.joined(separator: "\n")
    }

    /// Nil without any captions. `language` is the code of the text.
    public static func vtt(_ captions: [RenderTimeline.Caption], language: SpeechLanguage) -> String? {
        let lines = lines(captions)
        guard !lines.isEmpty else { return nil }
        func safe(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        func clock(_ seconds: Double) -> String { time(seconds).replacingOccurrences(of: ",", with: ".") }
        return "WEBVTT\nKind: captions\nLanguage: \(language.code)\n\n"
            + lines.map { "\(clock($0.start)) --> \(clock($0.end))\n\(safe(wrapped($0.text)))\n" }.joined(separator: "\n")
    }

    static func limit(_ text: String) -> Int { text.contains(where: TextPieces.isIdeographic) ? wideLineLength : lineLength }

    static func lines(_ captions: [RenderTimeline.Caption]) -> [Line] {
        var out: [Line] = []
        // A caption from a subtitle file is a line already: it goes out as it came in.
        var closed = false
        let ordered = captions.filter { $0.end > $0.start }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        for caption in ordered {
            // A blank line would end the entry early.
            let text = TextPieces.join(caption.text.split(whereSeparator: \.isNewline).map(String.init)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { continue }
            // A translation that stays over several cards is one text.
            if caption.continues == true, let last = out.last, last.text.hasSuffix(text), caption.start - last.end < pause {
                out[out.count - 1].end = max(last.end, caption.end)
                continue
            }
            let imported = caption.origin == SubtitleImport.origin && caption.continues != true
            defer { closed = imported }
            if let last = out.last, !imported, !closed, last.text.last.map({ !TextPieces.sentenceEnders.contains($0) }) ?? false, caption.start - last.end < pause,
               caption.end - last.start <= longest, wrapped(TextPieces.join([last.text, text])).split(separator: "\n").allSatisfy({ TextPieces.width($0) <= limit(text) }) {
                out[out.count - 1].text = TextPieces.join([last.text, text])
                out[out.count - 1].end = max(last.end, caption.end)
            } else {
                // Players show overlapping entries on top of each other in any order.
                if let last = out.last, last.end > caption.start { out[out.count - 1].end = max(caption.start, last.start + 0.001) }
                out.append(Line(text: text, start: caption.start, end: caption.end))
            }
        }
        return out
    }

    /// On two lines of about the same length when it does not fit on one.
    static func wrapped(_ text: String) -> String {
        guard TextPieces.width(text) > limit(text) else { return text }
        let words = TextPieces.split(text)
        // No line begins with a piece that belongs to the word before it.
        let cuts = (1..<max(1, words.count)).filter { !TextPieces.clings(words[$0]) }.map { (TextPieces.join(words[..<$0]), TextPieces.join(words[$0...])) }
        func longer(_ lines: (String, String)) -> Int { max(TextPieces.width(lines.0), TextPieces.width(lines.1)) }
        guard let best = cuts.min(by: { longer($0) < longer($1) }) else { return text }
        return best.0 + "\n" + best.1
    }

    static func time(_ seconds: Double) -> String {
        let ms = seconds > 0 ? Int((min(seconds, 359_999) * 1000).rounded()) : 0
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
