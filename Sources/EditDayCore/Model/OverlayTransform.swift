import Foundation

/// Translation in canvas fractions, scale about the overlay center, and opacity.
public struct OverlayTransform: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var scale: Double
    public var opacity: Double

    public init(x: Double = 0, y: Double = 0, scale: Double = 1, opacity: Double = 1) {
        self.x = x; self.y = y; self.scale = scale; self.opacity = opacity
    }

    public var isValid: Bool {
        [x, y, scale, opacity].allSatisfy(\.isFinite) &&
            (-2...2).contains(x) && (-2...2).contains(y) && (0.1...4).contains(scale) && (0...1).contains(opacity)
    }

    public var isIdentity: Bool { self == Self() }
}
