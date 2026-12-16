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

    public var mode: String
    public var overrides: [Override]
    public var extras: [String: JSONValue]

    public init(mode: String = "auto", overrides: [Override] = [], extras: [String: JSONValue] = [:]) {
        self.mode = mode; self.overrides = overrides; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case mode, overrides }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decode(String.self, forKey: .mode)
        overrides = try c.decode([Override].self, forKey: .overrides)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encode(overrides, forKey: .overrides)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
