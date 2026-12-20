import Foundation

/// A zoom key at an absolute source time. Interpolation describes the interval following the key.
public struct ZoomKeyframe: Codable, Sendable, Equatable, TimedKeyframe {
    public typealias Interpolation = KeyframeInterpolation

    public var sourceTime: Double
    public var scale: Double
    public var interpolation: Interpolation

    public init(sourceTime: Double, scale: Double, interpolation: Interpolation = .smooth) {
        self.sourceTime = sourceTime
        self.scale = scale
        self.interpolation = interpolation
    }

    public static let scaleRange = 1.0...4.0
    public var isValid: Bool {
        sourceTime.isFinite && sourceTime >= 0 && scale.isFinite && Self.scaleRange.contains(scale)
    }

    public var keyTime: Double { sourceTime }

    public static func ordered(_ keys: [Self]) -> [Self] { KeyframeCurve.ordered(keys) }

    public static func scale(at sourceTime: Double, keys: [Self]) -> Double {
        KeyframeCurve.sample(at: sourceTime, keys: keys, value: { $0.scale },
                             blend: { a, b, t in a + (b - a) * t }) ?? 1
    }
}
