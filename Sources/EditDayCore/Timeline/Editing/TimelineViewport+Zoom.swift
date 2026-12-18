import Foundation

extension TimelineViewport {
    /// Zoom as 0...1 for a slider: 0 = the whole video fits `width`, 1 = the maximum scale. Log scale, so each
    /// step of the slider changes the zoom by the same factor.
    public func zoomFraction(width: Double) -> Double {
        let fit = Self.fitting(duration: duration, width: width).pixelsPerSecond
        let top = Self.maxPixelsPerSecond
        guard top > fit, fit > 0 else { return 0 }
        return min(1, max(0, log(pixelsPerSecond / fit) / log(top / fit)))
    }

    /// The scale for a slider position (inverse of `zoomFraction`); the origin keeps `anchor` under the same x.
    public func withZoomFraction(_ fraction: Double, width: Double, anchor: Double) -> TimelineViewport {
        let fit = Self.fitting(duration: duration, width: width).pixelsPerSecond
        let f = min(1, max(0, fraction.isFinite ? fraction : 0))
        let target = fit * pow(Self.maxPixelsPerSecond / fit, f)
        return zoomed(by: target / pixelsPerSecond, around: anchor)
    }

    /// A viewport that shows `range` with `padding` (a fraction of its length) on each side, filling `width`.
    public static func showing(_ range: ClosedRange<Double>, duration: Double, width: Double,
                               padding: Double = 0.1) -> TimelineViewport {
        let span = max(range.upperBound - range.lowerBound, 0.04)
        let padded = span * (1 + 2 * padding)
        var v = TimelineViewport(duration: duration, pixelsPerSecond: width / padded)
        v.origin = range.lowerBound - span * padding
        return v
    }
}
