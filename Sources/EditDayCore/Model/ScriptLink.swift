import Foundation

/// The script a project's talent recording was matched to. Unknown JSON fields are kept in `extras`.
public struct ScriptLink: Codable, Sendable, Equatable {
    /// Project-relative path of the copied script, e.g. `script.md`.
    public var path: String
    /// Absolute path the script was matched from (e.g. the scripts folder).
    public var origin: String?
    /// `ScriptMatcher` score, 0…1.
    public var score: Double?
    public var extras: [String: JSONValue]

    public init(path: String, origin: String? = nil, score: Double? = nil, extras: [String: JSONValue] = [:]) {
        self.path = path; self.origin = origin; self.score = score; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case path, origin, score }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        origin = try c.decodeIfPresent(String.self, forKey: .origin)
        score = try c.decodeIfPresent(Double.self, forKey: .score)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encodeIfPresent(origin, forKey: .origin)
        try c.encodeIfPresent(score, forKey: .score)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
