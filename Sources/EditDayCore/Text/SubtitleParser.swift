import Foundation

/// Reads SubRip and WebVTT. The file is untrusted data: everything is bounded, markup is removed, nothing in it is acted on.
public enum SubtitleParser {
    public struct Cue: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var text: String
        public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
    }

    public struct Parsed: Equatable, Sendable {
        /// In time order, none overlapping, all longer than nothing and with text.
        public var cues: [Cue] = []
        public var empty = 0
        public var zeroLength = 0
        /// Cues that started together and became one.
        public var joined = 0
        /// Cues ended early because the next one had begun.
        public var trimmed = 0
        /// Lines that belong to no cue.
        public var stray = 0
    }

    public enum Failure: Error, Equatable {
        case tooLarge, notText, noCues
        case badTime(line: Int)
        case tooMuchText(line: Int)
        case tooManyCues

        public var message: String {
            switch self {
            case .tooLarge: "The file is over \(maxBytes / 1_000_000) MB; that is no subtitle file."
            case .notText: "The file is not text; choose an .srt or .vtt file."
            case .noCues: "The file has no subtitles: no line like 00:00:01,000 --> 00:00:02,000."
            case .badTime(let line): "Line \(line): the time cannot be read; write it as 00:00:01,000 --> 00:00:02,000."
            case .tooMuchText(let line): "Line \(line): one subtitle has over \(maxTextLength) characters."
            case .tooManyCues: "The file has over \(maxCues) subtitles."
            }
        }
    }

    public static let maxBytes = 5_000_000
    static let maxCues = 20_000
    static let maxTextLength = 1_000

    public static func parse(_ data: Data) throws(Failure) -> Parsed {
        guard data.count <= maxBytes else { throw .tooLarge }
        let text = try decode(data)
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let vtt = lines.first?.hasPrefix("WEBVTT") == true
        var out = Parsed(), cues: [Cue] = []
        var i = vtt ? 1 : 0
        // The header of a WebVTT file goes on to the first empty line.
        if vtt { while i < lines.count, !lines[i].isEmpty, !isTiming(lines[i]) { i += 1 } }
        while i < lines.count {
            let line = lines[i]
            if isTiming(line) {
                let (start, end) = try times(line, number: i + 1)
                var body: [String] = [], length = 0
                let first = i + 1
                i += 1
                while i < lines.count, !lines[i].isEmpty, !isTiming(lines[i]) {
                    // Without an empty line between them: the number of the next cue.
                    if i + 1 < lines.count, isTiming(lines[i + 1]), Int(lines[i]) != nil { break }
                    length += lines[i].count
                    guard length <= maxTextLength else { throw .tooMuchText(line: first) }
                    body.append(lines[i])
                    i += 1
                }
                let shown = body.map { plain($0, vtt: vtt) }.filter { !$0.isEmpty }
                if shown.isEmpty { out.empty += 1 } else if end <= start { out.zeroLength += 1 } else {
                    cues.append(Cue(start: start, end: end, text: TextPieces.join(shown)))
                    guard cues.count <= maxCues else { throw .tooManyCues }
                }
                continue
            }
            if vtt, ["NOTE", "STYLE", "REGION"].contains(where: { line == $0 || line.hasPrefix($0 + " ") }) {
                while i < lines.count, !lines[i].isEmpty { i += 1 }
                continue
            }
            // A number or an identifier stands before its times.
            if !line.isEmpty, Int(line) == nil, !(i + 1 < lines.count && isTiming(lines[i + 1])) { out.stray += 1 }
            i += 1
        }
        guard !cues.isEmpty || out.empty + out.zeroLength > 0 else { throw .noCues }
        for cue in cues.enumerated().sorted(by: { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }).map(\.element) {
            guard let last = out.cues.last else { out.cues.append(cue); continue }
            if cue.start - last.start < 0.001 {
                out.cues[out.cues.count - 1].text = TextPieces.join([last.text, cue.text])
                out.cues[out.cues.count - 1].end = max(last.end, cue.end)
                out.joined += 1
            } else {
                if last.end > cue.start { out.cues[out.cues.count - 1].end = cue.start; out.trimmed += 1 }
                out.cues.append(cue)
            }
        }
        return out
    }

    static func decode(_ data: Data) throws(Failure) -> String {
        let head = [UInt8](data.prefix(512))
        var text: String?
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { text = String(data: data.dropFirst(3), encoding: .utf8) }
        else if head.starts(with: [0xFF, 0xFE]) { text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        else if head.starts(with: [0xFE, 0xFF]) { text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        else if head.contains(0) {
            // UTF-16 without a mark: the digits and line ends have a zero byte on one side.
            let even = stride(from: 0, to: head.count, by: 2).count { head[$0] == 0 }
            let odd = stride(from: 1, to: head.count, by: 2).count { head[$0] == 0 }
            text = String(data: data, encoding: odd > even ? .utf16LittleEndian : .utf16BigEndian)
        } else {
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1)
        }
        guard let text, !text.unicodeScalars.contains("\0") else { throw .notText }
        return text
    }

    private static func isTiming(_ line: String) -> Bool {
        guard let arrow = line.range(of: "-->") else { return false }
        let before = line[..<arrow.lowerBound]
        return before.first?.isNumber == true && before.contains(":")
    }

    private static func times(_ line: String, number: Int) throws(Failure) -> (Double, Double) {
        guard let arrow = line.range(of: "-->"),
              let start = seconds(line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)),
              // Positions and settings may follow the end.
              let end = line[arrow.upperBound...].split(whereSeparator: \.isWhitespace).first.flatMap({ seconds(String($0)) })
        else { throw .badTime(line: number) }
        return (start, end)
    }

    /// `[h:]mm:ss[,.mmm]`, to the millisecond.
    static func seconds(_ text: String) -> Double? {
        var parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (2...3).contains(parts.count), let last = parts.popLast() else { return nil }
        let tail = last.split(separator: ",", omittingEmptySubsequences: false).flatMap { $0.split(separator: ".", omittingEmptySubsequences: false) }
        guard (1...2).contains(tail.count) else { return nil }
        func number(_ s: some StringProtocol, digits: Int) -> Int? {
            !s.isEmpty && s.count <= digits && s.allSatisfy { $0.isASCII && $0.isNumber } ? Int(s) : nil
        }
        guard let s = number(tail[0], digits: 2), s < 60, let m = number(parts[parts.count - 1], digits: 3),
              let h = parts.count == 2 ? number(parts[0], digits: 3) : 0 else { return nil }
        var ms = 0
        if tail.count == 2 {
            guard let n = number(tail[1], digits: 3) else { return nil }
            ms = n * [100, 10, 1][tail[1].count - 1]
        }
        return Double((h * 3600 + m * 60 + s) * 1000 + ms) / 1000
    }

    /// Without `<i>`, `<c.red>`, `<00:01.000>`, `{\an8}` and control characters.
    static func plain(_ line: String, vtt: Bool) -> String {
        var text = line.replacingOccurrences(of: #"\{\\[^}]*\}|</?[A-Za-z][^<>]*>|<[0-9][0-9:.]*>"#, with: "", options: .regularExpression)
        if vtt {
            for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&lrm;", ""), ("&rlm;", ""), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: character)
            }
        }
        // Direction overrides can make a line read as something else than it says.
        text.unicodeScalars.removeAll { ($0.properties.generalCategory == .control && $0 != "\t") || (0x202A...0x202E).contains($0.value) }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
