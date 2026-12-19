import Foundation

/// Clip speed limits and the slider's step rule: 0.05 steps up to 2×, 0.1 steps above (range 0.5–20×).
public enum PlaybackSpeed {
    public static let range: ClosedRange<Double> = 0.5...20
    public static let fineLimit = 2.0

    public static func clamp(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 1 }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// Snaps to 0.05 (≤ 2×) or 0.1 (> 2×) and clamps.
    public static func snapped(_ value: Double) -> Double {
        let v = clamp(value)
        let step = v <= fineLimit + 1e-9 ? 0.05 : 0.1
        let snapped = (v / step).rounded() * step
        return min(max((snapped * 100).rounded() / 100, range.lowerBound), range.upperBound)
    }

    /// Display text such as "1×" or "2.5×".
    public static func label(_ value: Double) -> String {
        let v = snapped(value)
        return v == v.rounded() ? "\(Int(v))×" : String(format: v * 100 == (v * 10).rounded() * 10 ? "%.1f×" : "%.2f×", v)
    }
}
