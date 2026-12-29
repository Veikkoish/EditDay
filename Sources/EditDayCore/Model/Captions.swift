import Foundation

/// Caption settings. `mode` is `auto` by default. Unknown JSON fields are kept in `extras`.
public struct Captions: Codable, Sendable, Equatable {
    /// A manual caption card text. Unknown JSON fields are kept in `extras`.
    /// Applied by `TimelineBuilder` via `CaptionOverrides` (see there for anchoring rules).
    public struct Override: Codable, Sendable, Equatable {
        /// Caption card index in the grouped-card space (`derived/captions.json` or the style's grouping).
        public var card: Int
        /// Replacement text, shown as typed (style lowercasing is not applied). Empty hides the card.
        public var text: String
        /// Source-time start of the card when the override was made. When set, the override is re-anchored
        /// to the card starting nearest to it (within `CaptionOverrides.anchorTolerance`) instead of by index.
        public var start: Double?
        /// Source-time end of the card when the override was made. When set (with `start`), the card's end must
        /// match too, so the text never lands on a shorter or longer regrouped card.
        public var end: Double?
        public var extras: [String: JSONValue]

        public init(card: Int, text: String, start: Double? = nil, end: Double? = nil,
                    extras: [String: JSONValue] = [:]) {
            self.card = card; self.text = text; self.start = start; self.end = end; self.extras = extras
        }

        enum CodingKeys: String, ExtrasCodingKeys { case card, text, start, end }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            card = try c.decode(Int.self, forKey: .card)
            text = try c.decode(String.self, forKey: .text)
            start = try c.decodeIfPresent(Double.self, forKey: .start)
            end = try c.decodeIfPresent(Double.self, forKey: .end)
            extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(card, forKey: .card)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(start, forKey: .start)
            try c.encodeIfPresent(end, forKey: .end)
            try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
        }
    }

    /// A manual caption card split or merge. Unknown JSON fields are kept in `extras`.
    /// Applied by `TimelineBuilder` via `CaptionBoundaries`, before overrides.
    public struct Boundary: Codable, Sendable, Equatable {
        public enum Op: String, Codable, Sendable { case split, merge }
        public var op: Op
        /// Source time: split = start of the first word of the new card; merge = start of the second card.
        public var at: Double
        public var extras: [String: JSONValue]

        public init(op: Op, at: Double, extras: [String: JSONValue] = [:]) {
            self.op = op; self.at = at; self.extras = extras
        }

        enum CodingKeys: String, ExtrasCodingKeys { case op, at }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            op = try c.decode(Op.self, forKey: .op)
            at = try c.decode(Double.self, forKey: .at)
            extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(op, forKey: .op)
            try c.encode(at, forKey: .at)
            try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
        }
    }

    /// A word drawn in the keyword color, anchored to what was said like a correction (`CaptionKeywords`), so it survives
    /// regrouping, cuts and corrections. A caption the user moved keeps its own marks. Unknown JSON fields are kept in `extras`.
    public struct Keyword: Codable, Sendable, Equatable {
        /// Source-time start of the word.
        public var start: Double
        /// The word when it was marked.
        public var text: String
        /// Source of the word, for a transcript of an edited timeline.
        public var source: String?
        public var extras: [String: JSONValue]

        public init(start: Double, text: String, source: String? = nil, extras: [String: JSONValue] = [:]) {
            self.start = start; self.text = text; self.source = source; self.extras = extras
        }

        enum CodingKeys: String, ExtrasCodingKeys { case start, text, source }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            start = try c.decode(Double.self, forKey: .start)
            text = try c.decode(String.self, forKey: .text)
            source = try c.decodeIfPresent(String.self, forKey: .source)
            extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(start, forKey: .start)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(source, forKey: .source)
            try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
        }
    }

    public var size: Double?
    public var centerY: Double?
    public var font: String?
    /// Per-project look overrides on top of the named style preset (`Project.style`). Nil = the preset's value.
    public var color: String?
    public var outlineColor: String?
    public var outlineWidth: Double?
    public var box: Bool?
    /// The word being said, pop-in and keyword color: also overrides on top of the preset, where `none` is off.
    public var highlight: CaptionHighlight?
    public var highlightColor: String?
    public var pop: CaptionPop?
    public var keywordColor: String?
    /// Marked words. Omitted from JSON when empty.
    public var keywords: [Keyword] = []
    public var manual: [RenderTimeline.Caption] = []
    public var suppressed: [String] = []
    public var mode: String
    public var overrides: [Override]
    /// Manual splits and merges, in the order they were made. Omitted from JSON when empty.
    public var boundaries: [Boundary]
    /// The captions in other languages. Omitted from JSON when empty.
    public var translations: [Translation] = []
    /// Language of the translation that is drawn and written as subtitles. Nil = the captions as they are.
    public var shown: String?
    public var extras: [String: JSONValue]

    public init(mode: String = "auto", overrides: [Override] = [], boundaries: [Boundary] = [],
                extras: [String: JSONValue] = [:]) {
        self.mode = mode; self.overrides = overrides; self.boundaries = boundaries; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case mode, overrides, boundaries, manual, suppressed, size, centerY, font, color, outlineColor, outlineWidth, box,
        highlight, highlightColor, pop, keywordColor, keywords, translations, shown }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = try c.decodeIfPresent(Double.self, forKey: .size)
        centerY = try c.decodeIfPresent(Double.self, forKey: .centerY)
        font = try c.decodeIfPresent(String.self, forKey: .font)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        outlineColor = try c.decodeIfPresent(String.self, forKey: .outlineColor)
        outlineWidth = try c.decodeIfPresent(Double.self, forKey: .outlineWidth)
        box = try c.decodeIfPresent(Bool.self, forKey: .box)
        highlight = try c.decodeIfPresent(CaptionHighlight.self, forKey: .highlight)
        highlightColor = try c.decodeIfPresent(String.self, forKey: .highlightColor)
        pop = try c.decodeIfPresent(CaptionPop.self, forKey: .pop)
        keywordColor = try c.decodeIfPresent(String.self, forKey: .keywordColor)
        keywords = try c.decodeIfPresent([Keyword].self, forKey: .keywords) ?? []
        mode = try c.decode(String.self, forKey: .mode)
        overrides = try c.decode([Override].self, forKey: .overrides)
        boundaries = try c.decodeIfPresent([Boundary].self, forKey: .boundaries) ?? []
        manual = try c.decodeIfPresent([RenderTimeline.Caption].self, forKey: .manual) ?? []
        suppressed = try c.decodeIfPresent([String].self, forKey: .suppressed) ?? []
        translations = try c.decodeIfPresent([Translation].self, forKey: .translations) ?? []
        shown = try c.decodeIfPresent(String.self, forKey: .shown)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(centerY, forKey: .centerY)
        try c.encodeIfPresent(font, forKey: .font)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(outlineColor, forKey: .outlineColor)
        try c.encodeIfPresent(outlineWidth, forKey: .outlineWidth)
        try c.encodeIfPresent(box, forKey: .box)
        try c.encodeIfPresent(highlight, forKey: .highlight)
        try c.encodeIfPresent(highlightColor, forKey: .highlightColor)
        try c.encodeIfPresent(pop, forKey: .pop)
        try c.encodeIfPresent(keywordColor, forKey: .keywordColor)
        if !keywords.isEmpty { try c.encode(keywords, forKey: .keywords) }
        try c.encode(mode, forKey: .mode)
        try c.encode(overrides, forKey: .overrides)
        if !boundaries.isEmpty { try c.encode(boundaries, forKey: .boundaries) }
        if manual != [] { try c.encode(manual, forKey: .manual) }
        if suppressed != [] { try c.encode(suppressed, forKey: .suppressed) }
        if !translations.isEmpty { try c.encode(translations, forKey: .translations) }
        try c.encodeIfPresent(shown, forKey: .shown)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

extension Captions {
    public mutating func setManualText(_ text: String, id: String) -> Bool {
        guard let i = manual.firstIndex(where: { $0.id == id }) else { return false }
        let text = SubtitleImport.isImported(manual[i]) ? SubtitleImport.unwrapped(text) : text
        manual[i].tokens = CaptionWords.aligned(text, to: manual[i])
        manual[i].text = text
        return true
    }
}
