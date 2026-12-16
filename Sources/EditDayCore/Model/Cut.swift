import Foundation

/// Framing for a cut, e.g. `{ "mode": "auto-face" }`. Unknown JSON fields are kept in `extras`.
public struct Crop: Codable, Sendable, Equatable {
    public var mode: String
    /// Mode-specific parameters.
    public var params: JSONValue?
    public var extras: [String: JSONValue]

    public init(mode: String, params: JSONValue? = nil, extras: [String: JSONValue] = [:]) {
        self.mode = mode; self.params = params; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case mode, params }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decode(String.self, forKey: .mode)
        params = try c.decodeJSONIfPresent(forKey: .params)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encodeIfPresent(params, forKey: .params)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

/// A kept range of a source. `in`/`out` are in source time (seconds).
/// Unknown JSON fields are kept in `extras`.
public struct Cut: Codable, Sendable, Equatable {
    public var id: String
    /// Source id.
    public var source: String
    public var `in`: Double
    public var out: Double
    public var crop: Crop?
    public var extras: [String: JSONValue]

    public init(
        id: String, source: String, in: Double, out: Double, crop: Crop? = nil,
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id; self.source = source; self.in = `in`; self.out = out
        self.crop = crop; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case id, source, `in`, out, crop
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = try c.decode(String.self, forKey: .source)
        self.in = try c.decode(Double.self, forKey: .in)
        out = try c.decode(Double.self, forKey: .out)
        crop = try c.decodeIfPresent(Crop.self, forKey: .crop)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(source, forKey: .source)
        try c.encode(self.in, forKey: .in)
        try c.encode(out, forKey: .out)
        try c.encodeIfPresent(crop, forKey: .crop)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
