import Foundation

/// Interpolation for the interval following a key.
public enum KeyframeInterpolation: String, Codable, Sendable, CaseIterable {
    case smooth, linear, hold

    public func progress(_ t: Double) -> Double {
        switch self {
        case .smooth: t * t * (3 - 2 * t)
        case .linear: t
        case .hold: 0
        }
    }
}

public protocol TimedKeyframe: Sendable {
    var keyTime: Double { get }
    var interpolation: KeyframeInterpolation { get }
    var isValid: Bool { get }
}

/// Shared ordering and sampling for all animated properties. Values hold outside the keyed range.
public enum KeyframeCurve {
    public static func ordered<K: TimedKeyframe>(_ keys: [K]) -> [K] {
        var unique: [Double: K] = [:]
        for key in keys where key.isValid { unique[key.keyTime] = key }
        return unique.values.sorted { $0.keyTime < $1.keyTime }
    }

    public static func sample<K: TimedKeyframe, Value>(at time: Double, keys: [K],
        value: (K) -> Value, blend: (Value, Value, Double) -> Value) -> Value? {
        let keys = ordered(keys)
        guard time.isFinite, let first = keys.first, let last = keys.last else { return nil }
        if time <= first.keyTime { return value(first) }
        if time >= last.keyTime { return value(last) }
        for (a, b) in zip(keys, keys.dropFirst()) where time < b.keyTime {
            let t = (time - a.keyTime) / (b.keyTime - a.keyTime)
            return blend(value(a), value(b), a.interpolation.progress(t))
        }
        return value(last)
    }

    public static func setting<K: TimedKeyframe>(at time: Double, keys: [K], tolerance: Double,
        update: (K) -> K, create: (Double) -> K) -> [K] {
        guard time.isFinite, time >= 0 else { return keys }
        var result = ordered(keys)
        if let index = nearestIndex(at: time, keys: result, tolerance: tolerance) {
            result[index] = update(result[index])
        } else {
            result.append(create(time))
        }
        return ordered(result)
    }

    public static func nearestIndex<K: TimedKeyframe>(at time: Double, keys: [K], tolerance: Double) -> Int? {
        keys.indices.filter { abs(keys[$0].keyTime - time) <= tolerance }
            .min { abs(keys[$0].keyTime - time) < abs(keys[$1].keyTime - time) }
    }
}

/// A complete overlay transform at a time in the original overlay's local seconds.
public struct OverlayKeyframe: Codable, Sendable, Equatable, TimedKeyframe {
    public var time: Double
    public var transform: OverlayTransform
    public var interpolation: KeyframeInterpolation

    public init(time: Double, transform: OverlayTransform, interpolation: KeyframeInterpolation = .smooth) {
        self.time = time; self.transform = transform; self.interpolation = interpolation
    }

    public var keyTime: Double { time }
    public var isValid: Bool { time.isFinite && time >= 0 && transform.isValid }

    public static func value(at time: Double, keys: [Self], fallback: OverlayTransform = .init()) -> OverlayTransform {
        KeyframeCurve.sample(at: time, keys: keys, value: { $0.transform }, blend: { a, b, t in
            func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
            return OverlayTransform(x: mix(a.x, b.x), y: mix(a.y, b.y), scale: mix(a.scale, b.scale),
                                    opacity: mix(a.opacity, b.opacity), rotation: mix(a.rotation, b.rotation))
        }) ?? fallback
    }
}
