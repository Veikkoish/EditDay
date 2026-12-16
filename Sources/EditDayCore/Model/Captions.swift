import Foundation

/// Caption settings. `mode` is `auto` by default. Unknown JSON fields are kept in `extras`.
public struct Captions: Codable, Sendable, Equatable {
    /// A manual caption card text. Unknown JSON fields are kept in `extras`.
    public struct Override: Codable, Sendable, Equatable {
        /// Caption card index.
        public var card: Int
        public var text: String
        public var extras: [String: JSONValue]

        public init(card: Int, text: String, extras: [String: JSONValue] = [:]) {
            self.card = card; self.text = text; self.extras = extras
        }

        enum CodingKeys: String, ExtrasCodingKeys { case card, text }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            card = try c.decode(Int.self, forKey: .card)
            text = try c.decode(String.self, forKey: .text)
            extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(card, forKey: .card)
            try c.encode(text, forKey: .text)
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
