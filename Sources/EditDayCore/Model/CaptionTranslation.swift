import Foundation

extension Captions {
    /// The captions in another language, card by card, kept beside the original, which stays what is edited and timed.
    /// Unknown JSON fields are kept in `extras`.
    public struct Translation: Codable, Sendable, Equatable {
        /// A `SpeechLanguage` code.
        public var language: String
        public var cards: [Card]
        public var extras: [String: JSONValue]

        public init(language: String, cards: [Card] = [], extras: [String: JSONValue] = [:]) {
            self.language = language; self.cards = cards; self.extras = extras
        }

        enum CodingKeys: String, ExtrasCodingKeys { case language, cards }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            language = try c.decode(String.self, forKey: .language)
            cards = try c.decodeIfPresent([Card].self, forKey: .cards) ?? []
            extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(language, forKey: .language)
            try c.encode(cards, forKey: .cards)
            try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
        }

        /// The translation of one card: found again by when it is said, like `Captions.Override`, or by the id of a caption the user made.
        public struct Card: Codable, Sendable, Equatable {
            /// Source-time start and end of the card.
            public var start: Double?
            public var end: Double?
            /// Source of its words, for a transcript of an edited timeline.
            public var source: String?
            public var caption: String?
            /// What the caption said when it was translated.
            public var original: String
            /// Empty = the text before it stays: a phrase over several cards.
            public var text: String
            /// Of an empty text: the card that phrase began with. If another comes before it now, the text does not stay.
            public var afterStart: Double?
            public var afterSource: String?
            public var afterCaption: String?
            public var extras: [String: JSONValue]

            public init(start: Double? = nil, end: Double? = nil, source: String? = nil, caption: String? = nil, original: String, text: String,
                        extras: [String: JSONValue] = [:]) {
                self.start = start; self.end = end; self.source = source; self.caption = caption
                self.original = original; self.text = text; self.extras = extras
            }

            enum CodingKeys: String, ExtrasCodingKeys { case start, end, source, caption, original, text, afterStart, afterSource, afterCaption }

            public init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                start = try c.decodeIfPresent(Double.self, forKey: .start)
                end = try c.decodeIfPresent(Double.self, forKey: .end)
                source = try c.decodeIfPresent(String.self, forKey: .source)
                caption = try c.decodeIfPresent(String.self, forKey: .caption)
                original = try c.decodeIfPresent(String.self, forKey: .original) ?? ""
                text = try c.decode(String.self, forKey: .text)
                afterStart = try c.decodeIfPresent(Double.self, forKey: .afterStart)
                afterSource = try c.decodeIfPresent(String.self, forKey: .afterSource)
                afterCaption = try c.decodeIfPresent(String.self, forKey: .afterCaption)
                extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
            }

            public func encode(to encoder: any Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encodeIfPresent(start, forKey: .start)
                try c.encodeIfPresent(end, forKey: .end)
                try c.encodeIfPresent(source, forKey: .source)
                try c.encodeIfPresent(caption, forKey: .caption)
                try c.encode(original, forKey: .original)
                try c.encode(text, forKey: .text)
                try c.encodeIfPresent(afterStart, forKey: .afterStart)
                try c.encodeIfPresent(afterSource, forKey: .afterSource)
                try c.encodeIfPresent(afterCaption, forKey: .afterCaption)
                try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
            }
        }
    }
}
