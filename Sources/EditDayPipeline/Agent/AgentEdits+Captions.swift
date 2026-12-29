import EditDayCore
import EditDayGraphics
import Foundation

/// `eday captions style`: the look of every caption, as `key=value` with the same names it prints.
public struct CaptionStyleReport: Codable, Sendable, Equatable {
    public var preset: String
    public var style: CaptionStyle
    public var presets: [String]

    public var humanLines: [String] {
        var parts = ["preset=\(preset)", "font=\"\(style.font)\"", "size=\(Format.number(style.size, 3))", "height=\(Format.number(style.centerY, 3))",
                     "color=\(style.color)", "outline=\(style.outlineColor)", "outlineWidth=\(Format.number(style.outlineWidth, 2))",
                     "box=\(style.box ? "on" : "off")", "highlight=\(style.highlight ?? .none)"]
        if style.highlight?.isDrawn == true { parts.append("highlightColor=\(style.highlightFill)") }
        parts += ["pop=\(style.pop ?? .none)", "keywordColor=\(style.keywordFill)"]
        return [parts.joined(separator: " "), "presets: " + presets.joined(separator: ", ")]
    }
}

public struct CaptionKeywordReport: Codable, Sendable, Equatable {
    public struct Mark: Codable, Sendable, Equatable {
        public var text: String
        /// The caption it shows in and when that starts; nil when it is not on the timeline now.
        public var caption: String?
        public var time: Double?
    }

    public var keywords: [Mark]

    init(_ content: SessionContent) {
        keywords = content.timeline.captions.flatMap { caption in
            CaptionWords.timed(caption).filter(\.isKeyword).map { Mark(text: $0.text, caption: SubtitleImport.unwrapped(caption.text), time: $0.start) }
        }
        if let words = content.inputs.words {
            // A caption that was moved keeps its own marks beside the ones on the transcript.
            let seen = Set(keywords.map { TextNormalizer.normalize($0.text) })
            keywords += CaptionKeywords.unseen(in: content.inputs.project, words: words, timeline: content.timeline)
                .filter { !seen.contains(TextNormalizer.normalize($0)) }.map { Mark(text: $0) }
        }
    }

    public var humanLines: [String] {
        guard !keywords.isEmpty else { return ["no keywords"] }
        let lines = keywords.prefix(28).map { mark in
            guard let time = mark.time, let caption = mark.caption else { return "\(mark.text): not on the timeline now" }
            return "\(Format.number(time)) s \(mark.text)" + (caption == mark.text ? "" : " in \"\(caption)\"")
        }
        return lines + (keywords.count > 28 ? ["and \(keywords.count - 28) more"] : [])
    }
}

extension CaptionStyleEdit {
    public static let keys = ["preset", "font", "size", "height", "color", "outline", "outlineWidth", "box", "highlight", "highlightColor", "pop", "keywordColor"]

    /// From `key=value` words.
    public init(fields: [String]) throws(PipelineError) {
        self.init()
        for field in fields {
            guard let mark = field.firstIndex(of: "=") else { throw .user("write settings as key=value, not \"\(field)\"") }
            let key = String(field[..<mark]), value = String(field[field.index(after: mark)...])
            switch key {
            case "preset": preset = value
            case "font": font = value
            case "size": size = try Self.number(value, key, 0.02...0.10)
            case "height": centerY = try Self.number(value, key, 0.1...0.9)
            case "color": color = value
            case "outline": outlineColor = value
            case "outlineWidth": outlineWidth = try Self.number(value, key, 0...0.4)
            case "box":
                guard ["on", "off", "true", "false"].contains(value) else { throw .user("box is on or off") }
                box = value == "on" || value == "true"
            case "highlight": highlight = CaptionHighlight(rawValue: value)
            case "highlightColor": highlightColor = value
            case "pop": pop = CaptionPop(rawValue: value)
            case "keywordColor": keywordColor = value
            default: throw .user("no caption setting \"\(key)\" (\(Self.keys.joined(separator: ", ")))")
            }
        }
    }

    private static func number(_ text: String, _ key: String, _ range: ClosedRange<Double>) throws(PipelineError) -> Double {
        guard let value = Double(text), range.contains(value) else {
            throw .user("\(key) is a number from \(Format.number(range.lowerBound)) to \(Format.number(range.upperBound))")
        }
        return value
    }
}

extension AgentEdits {
    public func captionStyle() async throws(PipelineError) -> CaptionStyleReport { Self.report(try await open().content) }

    private static func report(_ content: SessionContent) -> CaptionStyleReport {
        CaptionStyleReport(preset: content.inputs.project.style, style: content.inputs.style, presets: StyleLoader.presetIDs)
    }

    public func setCaptionStyle(_ fields: [String]) async throws(PipelineError) -> AgentEditResult {
        let edit = try CaptionStyleEdit(fields: fields)
        var result = try await perform { o throws(PipelineError) in
            (try await o.session.setCaptionStyle(edit, base: o.base), nil, "caption style " + fields.joined(separator: " "))
        }
        if edit.highlightColor != nil, let style = try? await captionStyle().style, style.highlight?.isDrawn != true {
            result.lines.append("note: the highlight is off; add highlight=color or highlight=box to see its color")
        }
        return result
    }

    public func captionKeywords() async throws(PipelineError) -> CaptionKeywordReport { CaptionKeywordReport(try await open().content) }

    /// Transcript words, by index.
    public func setKeywords(_ on: Bool, words: [Int]) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        let saved = try await opened.session.setKeywords(on, words: words, wordsDigest: opened.content.wordsDigest, expected: opened.base)
        let texts = Set(words).sorted().compactMap { opened.content.transcript.indices.contains($0) ? opened.content.transcript[$0].text : nil }
        let what = "\"\(TextPieces.join(texts).prefix(80))\""
        var lines = [saved.version == opened.base.version ? "\(what) already so; nothing changed" : "\(on ? "keyword" : "no longer a keyword") \(what) (v\(saved.version))"]
        if on {
            let content = await opened.session.content, seen = Set(CaptionKeywords.shownWords(content.timeline))
            let missing = Set(words).subtracting(seen).sorted().compactMap { content.transcript.indices.contains($0) ? content.transcript[$0].text : nil }
            if !missing.isEmpty {
                lines.append("note: \(missing.joined(separator: ", ")) shows in no generated caption (cut, or in a caption that was moved: mark those with --at)")
            }
        }
        return AgentEditResult(version: saved.version, id: nil, lines: lines)
    }

    /// Words of the caption at `time`; `text` nil = all of it.
    public func setKeywords(_ on: Bool, at time: Double, word text: String?) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        guard let caption = opened.content.timeline.captions.first(where: { $0.start <= time && time < $0.end }) else {
            throw .user("no caption at \(Format.number(time)) s")
        }
        var places: Set<Int>?
        if let text {
            let wanted = TextNormalizer.normalize(text)
            let found = CaptionWords.timed(caption).enumerated().filter { TextNormalizer.normalize($0.element.text) == wanted }.map(\.offset)
            guard !found.isEmpty else { throw .user("the caption at \(Format.number(time)) s is \"\(SubtitleImport.unwrapped(caption.text))\"; it has no \"\(text)\"") }
            places = Set(found)
        }
        let saved = try await opened.session.setKeywords(on, caption: caption.id, places: places, expected: opened.base)
        let what = "\"\(text ?? SubtitleImport.unwrapped(caption.text))\""
        return AgentEditResult(version: saved.version, id: caption.id, lines: [
            saved.version == opened.base.version ? "\(what) already so; nothing changed" : "\(on ? "keyword" : "no longer a keyword") \(what) (v\(saved.version))",
        ])
    }

    public func clearKeywords() async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in (try await o.session.clearKeywords(expected: o.base), nil, "removed all keywords") }
    }
}
