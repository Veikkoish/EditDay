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
        out.ramp = cut.ramp.map { SpeedRamp($0.points.map { .init(time: end - $0.time, speed: $0.speed) }, extras: $0.extras) }
        let keys = ZoomKeyframe.ordered(cut.zoomKeyframes ?? [])
        if !keys.isEmpty {
            out.zoomKeyframes = turned(keys, same: { $0.scale == $1.scale }) { key, time, interpolation in
                ZoomKeyframe(sourceTime: max(0, end - key.sourceTime + time), scale: key.scale, interpolation: interpolation)
            }
        }
        out.stabilize?.hold = cut.stabilize?.hold.map { max(0, end - $0) }
        // On V1 marks count file seconds, so the clip shows `in…out` of that clock before and after.
        out.highlights = cut.highlights?.compactMap {
            mirrored($0, shown: cut.in...max(cut.in, cut.out), shift: out.in - cut.in, around: end)
        }
        return out
    }

    /// Keys closer than this are one jump: the value before it and the value after it.
    static let jump = 0.001

    /// Ordered keys played backwards. `make` builds a key with the value of the given one, `offset` from its mirrored
    /// time. Interpolation belongs to the interval after a key, so it moves to the key that now starts it. A held value
    /// lasts until the next key, so backwards it starts at that key's place, right after a jump from the other value.
    static func turned<K: TimedKeyframe>(_ keys: [K], same: (K, K) -> Bool,
                                         make: (_ value: K, _ offset: Double, KeyframeInterpolation) -> K) -> [K] {
        var out: [K] = []
        for i in keys.indices.reversed() {
            let interpolation = keys[max(0, i - 1)].interpolation
            guard i > 0, interpolation == .hold, !same(keys[i - 1], keys[i]) else {
                let gap = i + 1 < keys.count ? keys[i + 1].keyTime - keys[i].keyTime : .infinity
                if keys[i].interpolation == .hold, gap < jump * 1.5, !same(keys[i], keys[i + 1]) {
                    // Turning a jump back: the key just added has this value already, so it takes over this interval.
                    out.removeLast()
                    out.append(make(keys[i], -gap, interpolation))
                } else {
                    out.append(make(keys[i], 0, interpolation))
                }
                continue
            }
            // Unless the interval before (backwards) already holds the other value, it needs a key of its own.
            if i == keys.count - 1 || keys[i].interpolation != .hold { out.append(make(keys[i], -jump, .hold)) }
            out.append(make(keys[i - 1], keys[i - 1].keyTime - keys[i].keyTime, .hold))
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
