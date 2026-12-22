import Foundation

/// The captions as a subtitle file (SubRip, `.srt`) for YouTube and other players. Cards of one to three words are joined into lines
/// people can read: up to two lines of 42 characters, ending at a full stop or a pause.
public enum Subtitles {
    struct Line: Equatable { var text: String, start: Double, end: Double }

    static let lineLength = 42
    static let longest = 6.0
    static let pause = 0.7

    /// Nil without any captions.
    public static func srt(_ captions: [RenderTimeline.Caption]) -> String? {
        let lines = lines(captions)
        guard !lines.isEmpty else { return nil }
        return lines.enumerated().map { "\($0 + 1)\n\(time($1.start)) --> \(time($1.end))\n\(wrapped($1.text))\n" }.joined(separator: "\n")
    }

    static func lines(_ captions: [RenderTimeline.Caption]) -> [Line] {
        var out: [Line] = []
        let ordered = captions.filter { $0.end > $0.start }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        for caption in ordered {
            // A blank line would end the entry early.
            let text = caption.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { continue }
            if let last = out.last, last.text.last.map({ !".?!…".contains($0) }) ?? false, caption.start - last.end < pause,
               caption.end - last.start <= longest, wrapped(last.text + " " + text).split(separator: "\n").allSatisfy({ $0.count <= lineLength }) {
                out[out.count - 1].text += " " + text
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
        guard text.count > lineLength else { return text }
        let words = text.split(separator: " ")
        let cuts = (1..<max(1, words.count)).map { (words[..<$0].joined(separator: " "), words[$0...].joined(separator: " ")) }
        guard let best = cuts.min(by: { max($0.0.count, $0.1.count) < max($1.0.count, $1.1.count) }) else { return text }
        return best.0 + "\n" + best.1
    }

    static func time(_ seconds: Double) -> String {
        let ms = seconds > 0 ? Int((min(seconds, 359_999) * 1000).rounded()) : 0
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
