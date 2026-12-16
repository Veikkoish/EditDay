import Foundation

/// Transcript pointer plus manual word corrections. Unknown JSON fields are kept in `extras`.
public struct Transcript: Codable, Sendable, Equatable {
    /// A manual word correction. Unknown JSON fields are kept in `extras`.
    ///
    /// `start`/`original` anchor the correction to a word by time and text, so it survives a re-transcription
    /// with another engine (word indices differ between engines). Corrections without them are "legacy" and
    /// only apply by index to the engine they were made on.
    public struct Correction: Codable, Sendable, Equatable {
        /// Word index (re-anchored on every rebuild when `start` is set).
        public var word: Int
        public var text: String
        /// Text of the word being corrected, as it was before the correction.
        public var original: String?
        /// Start time of the word being corrected (seconds).
        public var start: Double?
        public var extras: [String: JSONValue]

        public init(word: Int, text: String, original: String? = nil, start: Double? = nil, extras: [String: JSONValue] = [:]) {
            self.word = word; self.text = text; self.original = original; self.start = start; self.extras = extras
        }

        enum CodingKeys: String, ExtrasCodingKeys { case word, text, original, start }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            word = try c.decode(Int.self, forKey: .word)
            text = try c.decode(String.self, forKey: .text)
            original = try c.decodeIfPresent(String.self, forKey: .original)
            start = try c.decodeIfPresent(Double.self, forKey: .start)
            extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(word, forKey: .word)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(original, forKey: .original)
            try c.encodeIfPresent(start, forKey: .start)
            try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
        }
    }

    /// e.g. `apple`, `whisper`.
    public var engine: String
    /// Project-relative words file, e.g. `derived/words.json`.
    public var file: String
    public var corrections: [Correction]
    public var extras: [String: JSONValue]

    public init(engine: String, file: String, corrections: [Correction] = [], extras: [String: JSONValue] = [:]) {
        self.engine = engine; self.file = file; self.corrections = corrections; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case engine, file, corrections }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decode(String.self, forKey: .engine)
        file = try c.decode(String.self, forKey: .file)
        corrections = try c.decode([Correction].self, forKey: .corrections)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(engine, forKey: .engine)
        try c.encode(file, forKey: .file)
        try c.encode(corrections, forKey: .corrections)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
