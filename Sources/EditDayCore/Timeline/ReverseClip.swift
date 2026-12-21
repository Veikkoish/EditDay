import Foundation

/// Where a reversed media file came from. File time 0 is `end` of the original, and it plays back to `start`.
/// Kept as a sidecar beside the file, so any clip using it can be turned forward again.
public struct ReversedMedia: Codable, Sendable, Equatable {
    /// Project-relative path of the original.
    public var original: String
    public var start: Double
    public var end: Double
    public var length: Double { end - start }

    public init(original: String, start: Double, end: Double) {
        self.original = original; self.start = start; self.end = end
    }
}

/// Timing of reversed clips. Pure: the same mirror turns a clip backwards and forwards again.
public enum ReverseClip {
    public static let folder = "media/reversed"
    /// Extra footage kept on each side, so a reversed clip can still be trimmed outward a little.
    public static let handle = 2.0

    public static func isReversed(path: String?) -> Bool { path?.hasPrefix(folder + "/") == true }

    /// Footage to reverse for a clip that uses `range` of a file lasting `duration`.
    public static func window(_ range: ClosedRange<Double>, duration: Double) -> ClosedRange<Double> {
        let low = max(0, range.lowerBound - handle)
        return low...max(low, min(duration, range.upperBound + handle))
    }

    /// The same clip on the mirrored file. `end` is the original time at file time 0 (either direction).
    public static func mirror(_ cut: Cut, source: String, end: Double) -> Cut {
        var out = cut
        out.source = source
        out.in = max(0, end - cut.out)
        out.out = out.in + (cut.out - cut.in)
        let keys = ZoomKeyframe.ordered(cut.zoomKeyframes ?? [])
        if !keys.isEmpty {
            // Interpolation belongs to the interval after a key, so it moves to the key that now starts it.
            out.zoomKeyframes = keys.indices.reversed().map { i in
                ZoomKeyframe(sourceTime: max(0, end - keys[i].sourceTime), scale: keys[i].scale,
                             interpolation: keys[max(0, i - 1)].interpolation)
            }
        }
        return out
    }

    /// Start offset in a mirrored file of `length` seconds for an overlay that used `offset` and lasts `duration`
    /// on the original side. Overlays longer than the file loop.
    public static func mirroredOffset(_ offset: Double, duration: Double, length: Double) -> Double {
        guard length > 0 else { return 0 }
        let rest = (length - offset - duration).truncatingRemainder(dividingBy: length)
        let positive = rest < -1e-6 ? rest + length : max(0, rest)
        return length - positive < 1e-6 ? 0 : positive
    }
}
