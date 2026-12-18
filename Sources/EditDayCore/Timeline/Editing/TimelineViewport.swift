import Foundation

/// Output time ↔ view x mapping of the editor timeline. Pure.
public struct TimelineViewport: Sendable, Equatable {
    public var duration: Double
    public var pixelsPerSecond: Double
    /// Output seconds at x = 0.
    public var origin: Double

    public static let minPixelsPerSecond = 0.001, maxPixelsPerSecond = 2400.0

    public init(duration: Double, pixelsPerSecond: Double, origin: Double = 0) {
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.pixelsPerSecond = Self.clampScale(pixelsPerSecond)
        self.origin = origin
    }

    public func x(at t: Double) -> Double { (t - origin) * pixelsPerSecond }

    /// Output time at `x`, clamped to [0, duration].
    public func time(at x: Double) -> Double {
        min(max(0, origin + x / pixelsPerSecond), max(0, duration))
    }

    /// Zooms so that `t` stays under the same x. The origin is not clamped.
    public func zoomed(by factor: Double, around t: Double) -> TimelineViewport {
        guard factor.isFinite, factor > 0 else { return self }
        let scale = Self.clampScale(pixelsPerSecond * factor)
        var out = self
        out.origin = t - (t - origin) * pixelsPerSecond / scale
        out.pixelsPerSecond = scale
        return out
    }

    public static func fitting(duration: Double, width: Double) -> TimelineViewport {
        guard duration.isFinite, duration > 0, width.isFinite, width > 0 else {
            return TimelineViewport(duration: duration, pixelsPerSecond: minPixelsPerSecond)
        }
        return TimelineViewport(duration: duration, pixelsPerSecond: width / duration)
    }

    static func clampScale(_ v: Double) -> Double {
        guard !v.isNaN else { return minPixelsPerSecond }
        return min(max(v, minPixelsPerSecond), maxPixelsPerSecond)
    }
}
