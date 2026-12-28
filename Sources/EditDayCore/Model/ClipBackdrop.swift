import Foundation

/// What fills the canvas around a V1 clip that does not cover it. An unknown kind (from a newer version) is kept and drawn as none.
public enum ClipBackdropKind: OpenStringEnum {
    /// The clip's own picture, filling the canvas, blurred and a little darker.
    case blur
    case unknown(String)

    public init(rawValue: String) { self = rawValue == "blur" ? .blur : .unknown(rawValue) }

    public var rawValue: String {
        switch self {
        case .blur: "blur"
        case .unknown(let value): value
        }
    }
}

/// Unknown JSON fields are kept in `extras`.
public struct ClipBackdrop: Codable, Sendable, Equatable {
    public var kind: ClipBackdropKind
    /// 0.1 = shapes can still be made out, 1 = only colors are left.
    public var strength: Double
    public var extras: [String: JSONValue]

    public static let defaultStrength = 0.5
    public static let range = 0.1...1.0

    public init(_ kind: ClipBackdropKind = .blur, strength: Double = defaultStrength, extras: [String: JSONValue] = [:]) {
        self.kind = kind; self.strength = strength; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case kind, strength }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(ClipBackdropKind.self, forKey: .kind) ?? .blur
        strength = try c.decodeIfPresent(Double.self, forKey: .strength) ?? Self.defaultStrength
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(strength, forKey: .strength)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    public var isValid: Bool { strength.isFinite && Self.range.contains(strength) }
    /// How strong the blur is that is drawn; nil = none.
    public var blur: Double? { kind == .blur && isValid ? strength : nil }

    /// The blur's standard deviation as a part of the canvas's shorter side: the same look at every size.
    public static func radius(_ strength: Double) -> Double { 0.012 + 0.06 * strength }
    /// How bright the blurred copy is beside the picture.
    public static let brightness = 0.7
}
