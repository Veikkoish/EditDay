import Foundation

/// Translation in canvas fractions, scale about the overlay center, and opacity.
public struct OverlayTransform: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var scale: Double
    public var opacity: Double
    /// Clockwise degrees as seen, about the overlay's `OverlayPivot`. 0 (absent in the file) = upright.
    public var rotation: Double = 0

    public var extras: [String: JSONValue] = [:]

    public init(x: Double = 0, y: Double = 0, scale: Double = 1, opacity: Double = 1, rotation: Double = 0) {
        self.x = x; self.y = y; self.scale = scale; self.opacity = opacity; self.rotation = rotation
    }

    public var isValid: Bool {
        [x, y, scale, opacity, rotation].allSatisfy(\.isFinite) &&
            (-2...2).contains(x) && (-2...2).contains(y) && (0.1...4).contains(scale) && (0...1).contains(opacity) && (-360...360).contains(rotation)
    }

    public var isIdentity: Bool { self == Self() }
    /// Whether it lies elsewhere, turned or in another size than by itself. Opacity alone does not count.
    public var moves: Bool { x != 0 || y != 0 || scale != 1 || rotation != 0 }
    enum CodingKeys: String, ExtrasCodingKeys { case x, y, scale, opacity, rotation }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        scale = try c.decode(Double.self, forKey: .scale)
        opacity = try c.decode(Double.self, forKey: .opacity)
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(scale, forKey: .scale)
        try c.encode(opacity, forKey: .opacity)
        if rotation != 0 { try c.encode(rotation, forKey: .rotation) }
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

}
