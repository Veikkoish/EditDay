import Foundation

/// Output format. Unknown JSON fields are kept in `extras`.
public struct Format: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var fps: Double
    public var extras: [String: JSONValue]

    public init(width: Int, height: Int, fps: Double, extras: [String: JSONValue] = [:]) {
        self.width = width; self.height = height; self.fps = fps; self.extras = extras
    }

    /// 1080×1920 @ 30.
    public static let vertical1080 = Format(width: 1080, height: 1920, fps: 30)

    enum CodingKeys: String, ExtrasCodingKeys { case width, height, fps }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        fps = try c.decode(Double.self, forKey: .fps)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(fps, forKey: .fps)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

/// Width × height in pixels. Unknown JSON fields are kept in `extras`.
public struct PixelSize: Codable, Sendable, Equatable, Hashable {
    public var width: Int
    public var height: Int
    public var extras: [String: JSONValue]

    public init(width: Int, height: Int, extras: [String: JSONValue] = [:]) {
        self.width = width; self.height = height; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case width, height }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
