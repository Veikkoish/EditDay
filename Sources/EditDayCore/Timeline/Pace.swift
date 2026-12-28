import Foundation

/// How a clip's footage runs over the timeline: one speed, or a speed that changes. The one place that turns source seconds into
/// timeline seconds and back. Without a ramp it is the plain division it always was, to the last bit.
public struct Pace: Sendable, Equatable {
    public static let normal = Pace()

    /// The clip's own speed; a ramp multiplies it.
    public let speed: Double
    /// Valid, and never all 1.
    public let ramp: SpeedRamp?

    public init(speed: Double = 1, ramp: SpeedRamp? = nil) {
        self.speed = speed
        self.ramp = ramp.flatMap { $0.isValid && $0.points.contains { $0.speed != 1 } ? $0 : nil }
    }

    /// Plays as recorded.
    public var isNormal: Bool { speed == 1 && ramp == nil }

    /// Timeline seconds from source second `a` to `b`; negative when `b` is earlier.
    public func length(from a: Double, to b: Double) -> Double {
        guard let ramp else { return (b - a) / speed }
        return (ramp.played(to: b) - ramp.played(to: a)) / speed
    }

    /// The source second that plays `seconds` of the timeline after `a` (before it, when negative).
    public func source(from a: Double, after seconds: Double) -> Double {
        guard let ramp else { return a + seconds * speed }
        return ramp.source(at: ramp.played(to: a) + seconds * speed)
    }

    /// Source seconds per timeline second at source second `s`.
    public func rate(at s: Double) -> Double {
        guard ramp != nil else { return speed }
        return 0.002 / max(1e-9, length(from: s - 0.001, to: s + 0.001))
    }

    /// `a…b` divided where the speed changes, so that each stretch plays at one speed. Source seconds, first `a`, last `b`.
    public func edges(from a: Double, to b: Double) -> [Double] {
        [a] + (ramp?.knots ?? []).map(\.source).filter { $0 > a + 1e-6 && $0 < b - 1e-6 } + [b]
    }
}

extension Cut {
    /// A still has none.
    public var pace: Pace { freeze == nil ? Pace(speed: effectiveSpeed, ramp: ramp) : .normal }
}
