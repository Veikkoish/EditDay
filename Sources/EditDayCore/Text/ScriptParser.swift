import Foundation

/// A `[broll: …]` marker found in a script, kept for Phase 5.
public struct BrollMarker: Sendable, Equatable {
    public var text: String
    /// Index into `ParsedScript.paragraphs` of the paragraph the marker sits in (or precedes).
    public var paragraphIndex: Int
    public init(text: String, paragraphIndex: Int) { self.text = text; self.paragraphIndex = paragraphIndex }
}

/// A markdown script reduced to what is spoken.
public struct ParsedScript: Sendable, Equatable {
    public var title: String?
    /// Spoken paragraphs joined by blank lines.
    public var spokenText: String
    public var paragraphs: [String]
    /// Vocabulary candidates in first-seen order (de-duplicated case-insensitively).
    public var terms: [String]
    public var brollMarkers: [BrollMarker]

    public init(
        title: String? = nil, spokenText: String, paragraphs: [String], terms: [String] = [],
        brollMarkers: [BrollMarker] = []
    ) {
        self.title = title; self.spokenText = spokenText; self.paragraphs = paragraphs
        self.terms = terms; self.brollMarkers = brollMarkers
    }

    /// Normalized spoken tokens.
    public var tokens: [String] { TextNormalizer.tokens(spokenText) }
}

/// Parses a markdown talking-head script.
///
/// Dropped: the `# ` title (kept as `title`), other headings, metadata lines (`**Format:** …`),
/// `[broll: …]` markers (extracted), and everything from a line `In the comments:` on (description text).
public enum ScriptParser {
    public static func parse(_ markdown: String, language: SpeechLanguage = .english) -> ParsedScript {
        var title: String?
        var paragraphs: [String] = []
        var paragraphLines: [[String]] = []
        var current: [String] = []
        var markers: [BrollMarker] = []

        func endParagraph() {
            if !current.isEmpty {
                paragraphs.append(current.joined(separator: " "))
                paragraphLines.append(current)
                current = []
            }
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if isCommentsHeader(line) { break }
            if line.isEmpty { endParagraph(); continue }
            if line.hasPrefix("#") {
                let text = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if title == nil, line.hasPrefix("# ") { title = text }
                endParagraph()
                continue
            }
            if isMetadata(line) { continue }
            let (stripped, found) = extractBroll(line)
            for text in found { markers.append(BrollMarker(text: text, paragraphIndex: paragraphs.count)) }
            line = stripMarkup(stripped).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            current.append(line)
        }
        endParagraph()
        // A marker after the last paragraph points at the last one.
        if !paragraphs.isEmpty {
            for i in markers.indices where markers[i].paragraphIndex >= paragraphs.count {
                markers[i].paragraphIndex = paragraphs.count - 1
            }
        }
        let terms = extractTerms(paragraphLines.flatMap { $0 }, language: language)
        return ParsedScript(
            title: title, spokenText: paragraphs.joined(separator: "\n\n"), paragraphs: paragraphs,
            terms: terms, brollMarkers: markers)
    }

    // MARK: - Lines

    static func isCommentsHeader(_ line: String) -> Bool {
        var s = stripMarkup(line).trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasSuffix(":") { s.removeLast() }
        return s.trimmingCharacters(in: .whitespaces) == "in the comments"
    }

    /// `**Key:** value` or `Key:: value`-style metadata.
    static func isMetadata(_ line: String) -> Bool {
        guard line.hasPrefix("**") else { return false }
        let rest = line.dropFirst(2)
        guard let close = rest.range(of: "**") else { return false }
        let inside = rest[rest.startIndex..<close.lowerBound]
        let after = rest[close.upperBound...]
        return inside.hasSuffix(":") || after.hasPrefix(":")
    }

    /// Removes `[broll: …]` markers (case-insensitive) and returns their texts.
    static func extractBroll(_ line: String) -> (String, [String]) {
        var out = ""
        var found: [String] = []
        var rest = Substring(line)
        while let open = rest.firstIndex(of: "[") {
            let after = rest[rest.index(after: open)...]
            guard after.lowercased().hasPrefix("broll:"), let close = after.firstIndex(of: "]") else {
                out += rest[...open]
                rest = after
                continue
            }
            out += rest[..<open]
            let body = after[after.index(after.startIndex, offsetBy: 6)..<close]
            found.append(body.trimmingCharacters(in: .whitespaces))
            rest = after[after.index(after: close)...]
        }
        out += rest
        return (out, found)
    }

    /// Drops markdown emphasis/code markers and list bullets.
    static func stripMarkup(_ line: String) -> String {
        var s = line.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
        for bullet in ["- ", "+ ", "> "] where s.hasPrefix(bullet) { s = String(s.dropFirst(bullet.count)) }
        return s
    }

    // MARK: - Terms

    static let pronounI: Set<String> = ["i", "i'm", "i've", "i'll", "i'd"]

    /// Terms: words with digits/symbols, all-caps (≥2 letters), mixed case (eSIM, SIMs),
    /// and capitalized words not at a sentence start (Ki). Each line starts a sentence. A word the script also writes in
    /// lowercase is an ordinary one, capitalized for emphasis ("do NOT") or after a stop this does not see.
    static func extractTerms(_ lines: [String], language: SpeechLanguage = .english) -> [String] {
        var terms: [String] = []
        var seen: Set<String> = []
        let ordinary = Set(lines.flatMap { TextNormalizer.chunks($0) }.map { TextNormalizer.trimOuterPunctuation($0) }
            .filter { word in word.allSatisfy { $0.isLetter || "'’".contains($0) } && word == word.lowercased() })
        for line in lines {
            var sentenceStart = true
            for chunk in TextNormalizer.chunks(line) {
                var word = TextNormalizer.trimOuterPunctuation(chunk)
                let endsSentence = chunk.last { !"\"'”’»)]".contains($0) }.map { ":".contains($0) || TextPieces.sentenceEnders.contains($0) } ?? false
                defer { sentenceStart = endsSentence }
                // "SIM:n", "USA:han": Finnish and Swedish bend an abbreviation after a colon.
                if !language.isEnglish, let colon = word.firstIndex(of: ":"), word[..<colon].contains(where: \.isUppercase) { word = String(word[..<colon]) }
                for suffix in ["'s", "’s"] where language.isEnglish && word.hasSuffix(suffix) && word.count > 3 {
                    word = String(word.dropLast(2))
                }
                guard !word.isEmpty, isTerm(word, sentenceStart: sentenceStart || !language.capitalsMarkNames) else { continue }
                let key = word.lowercased()
                if ordinary.contains(key), !isMixedCase(word) { continue }
                if seen.insert(key).inserted { terms.append(word) }
            }
        }
        return terms
    }

    /// eSIM, SIMs, iPhone: written that way on purpose.
    static func isMixedCase(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        return letters.dropFirst().contains(where: \.isUppercase) && !letters.allSatisfy(\.isUppercase)
    }

    static func isTerm(_ word: String, sentenceStart: Bool) -> Bool {
        let lower = word.lowercased().replacingOccurrences(of: "’", with: "'")
        if pronounI.contains(lower) { return false }
        let letters = word.filter(\.isLetter)
        let hasDigit = word.contains { $0.isNumber || TextNormalizer.superscripts[$0] != nil }
        if hasDigit { return !word.allSatisfy { $0.isNumber || $0 == "." || $0 == "," } }
        if word.contains(where: { !$0.isLetter && !"'’".contains($0) }) { return true }  // one-way, C++, Node.js
        if letters.count >= 2, letters.allSatisfy(\.isUppercase) { return true }
        if letters.dropFirst().contains(where: \.isUppercase) { return true }
        if let first = letters.first, first.isUppercase, !sentenceStart { return true }
        return false
    }
}
