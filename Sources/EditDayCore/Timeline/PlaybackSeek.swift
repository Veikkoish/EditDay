import Foundation

/// Converts a normalized preview position into a valid source time.
public enum PlaybackSeek {
    public static func seconds(fraction: Double, duration: Double) -> Double? {
        guard fraction.isFinite, duration.isFinite, duration > 0 else { return nil }
        return min(1, max(0, fraction)) * duration
    }
}
