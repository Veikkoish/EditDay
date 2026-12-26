import Foundation

/// Steadying of one clip's picture. How the camera moved is measured per file and kept apart (`CameraMotion`), so this
/// can change without measuring again. Unknown JSON fields are kept in `extras`.
public struct Stabilization: Codable, Sendable, Equatable {
    /// 0 takes out the fine shaking only, 1 also slow swaying; it may crop more the stronger it is.
    public var strength: Double
    /// Hold the camera still, as it stood at this second of the file. Nil = only smooth its movement.
    public var hold: Double?
    public var extras: [String: JSONValue]

    public static let defaultStrength = 0.5

    public init(strength: Double = defaultStrength, hold: Double? = nil, extras: [String: JSONValue] = [:]) {
        self.strength = strength; self.hold = hold; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case strength, hold }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        strength = try c.decodeIfPresent(Double.self, forKey: .strength) ?? Self.defaultStrength
        hold = try c.decodeIfPresent(Double.self, forKey: .hold)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(strength, forKey: .strength)
        try c.encodeIfPresent(hold, forKey: .hold)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    public var isValid: Bool { (0...1).contains(strength) && (hold.map { $0.isFinite && $0 >= 0 } ?? true) }

    /// How far (seconds, one standard deviation) the camera's path is averaged.
    var reach: Double { 0.15 + 1.05 * strength }
    /// The most the picture may be enlarged to hide the moving edges.
    var mostZoom: Double { hold == nil ? 1.04 + 0.26 * strength : 1.1 + 0.3 * strength }
}
