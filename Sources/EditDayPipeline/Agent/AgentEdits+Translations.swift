import EditDayCore
import Foundation

/// The captions with their translation, to fill in: `eday captions translate <language>`.
public struct CaptionTranslationReport: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable {
        public var caption: Int
        public var time: Double
        public var original: String
        /// Nil = none yet; empty = the text before it stays.
        public var text: String?
        public var changed: Bool?
        public var beginsPhrase: Bool
    }

    public var version: Int
    public var language: String
    public var shown: Bool
    public var rows: [Row]

    init(_ language: SpeechLanguage, content: SessionContent, version: Int) {
        self.version = version
        self.language = language.code
        shown = content.shownTranslation == language
        rows = content.translation(language).map { unit in
            Row(caption: unit.index, time: content.captions[unit.index].outputStart, original: unit.original, text: unit.text.map(SubtitleImport.unwrapped),
                changed: unit.isStale ? true : nil, beginsPhrase: unit.beginsPhrase)
        }
    }

    public var missing: Int { rows.count { $0.text == nil } }

    public var humanLines: [String] {
        guard !rows.isEmpty else { return ["no captions; run eday transcribe and eday captions first"] }
        let name = SpeechLanguage(language)?.name ?? language, changed = rows.count { $0.changed == true }
        var lines = ["\(name), v\(version): \(rows.count - missing) of \(rows.count) captions translated"
            + (changed > 0 ? ", \(changed) changed since" : "") + (shown ? "; shown" : missing == rows.count ? "" : "; not shown (eday captions show \(language))")]
        for (i, row) in rows.enumerated() {
            if i > 0, row.beginsPhrase { lines.append("") }
            let text = row.text.map { $0.isEmpty ? "  => (the text before it stays)" : "  => \($0)" } ?? ""
            lines.append("\(row.caption)=\(row.original)\(text)\(row.changed == true ? "  (the original changed)" : "")")
        }
        return lines
    }
}

extension AgentEdits {
    public static func language(_ text: String) throws(PipelineError) -> SpeechLanguage {
        guard let language = SpeechLanguage(text) else { throw .user("\"\(text)\" is no language; use a code such as fi, or see eday languages") }
        return language
    }

    /// `3=text` a line; empty lines and lines that begin with # are skipped. Nothing after the = means that the text before it stays.
    public static func translations(_ lines: [String]) throws(PipelineError) -> [Int: String] {
        var out: [Int: String] = [:]
        for line in lines {
            let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let index = Int(parts[0].trimmingCharacters(in: .whitespaces)), index >= 0 else {
                throw .user("\"\(line.prefix(40))\": write the number of the caption, = and its translation, such as 3=tekstini")
            }
            guard out.updateValue(String(parts[1]), forKey: index) == nil else { throw .user("caption \(index) is there twice") }
        }
        return out
    }

    public func captionTranslation(_ language: SpeechLanguage) async throws(PipelineError) -> CaptionTranslationReport {
        let opened = try await open()
        return CaptionTranslationReport(language, content: opened.content, version: opened.base.version)
    }

    public func translateCaptions(_ texts: [Int: String], to language: SpeechLanguage) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        let saved = try await opened.session.setTranslations(texts, language: language, wordsDigest: opened.content.wordsDigest, expected: opened.base)
        let report = CaptionTranslationReport(language, content: await opened.session.content, version: saved.version)
        var lines = ["\(language.name): \(report.rows.count - report.missing) of \(report.rows.count) captions (v\(saved.version))"]
        let missing = report.rows.filter { $0.text == nil }.map { String($0.caption) }
        if !missing.isEmpty { lines.append("still in the original: \(missing.prefix(20).joined(separator: ", "))\(missing.count > 20 ? ", …" : "")") }
        let alone = report.rows.filter { texts[$0.caption] == "" && $0.text == nil }.map { String($0.caption) }
        if !alone.isEmpty { lines.append("note: no translated caption comes before \(alone.joined(separator: ", ")), so nothing can stay there") }
        if !report.shown { lines.append("shown with: eday captions show \(language.code)") }
        return AgentEditResult(version: saved.version, id: nil, lines: lines)
    }

    /// Nil = as spoken.
    public func showCaptions(in language: SpeechLanguage?) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            (try await o.session.showCaptions(in: language, expected: o.base), nil, language.map { "captions shown in \($0.name)" } ?? "captions shown as spoken")
        }
    }

    public func removeTranslation(_ language: SpeechLanguage) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            (try await o.session.removeTranslation(language, expected: o.base), nil, "removed the \(language.name) captions")
        }
    }
}
