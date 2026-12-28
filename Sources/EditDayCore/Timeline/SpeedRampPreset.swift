import Foundation

/// Calm ramps to start from. The changes take a quarter of the clip, at most 1.5 s of it, so that they are seen as one movement.
public enum SpeedRampPreset: String, CaseIterable, Sendable {
    /// Begins slowly and gets up to speed.
    case easeIn
    /// Slows down towards the end.
    case easeOut
    case slowMiddle
    case fastMiddle

    public var title: String {
        switch self {
        case .easeIn: "Ease In"
        case .easeOut: "Ease Out"
        case .slowMiddle: "Slow in the Middle"
        case .fastMiddle: "Faster in the Middle"
        }
    }

    /// The speed the ramp goes to, times the clip's own.
    public var speed: Double { self == .fastMiddle ? 2 : 0.5 }

    /// For footage from `start` to `end` (source seconds). Nil when it is too short to change speed in.
    public func ramp(from start: Double, to end: Double) -> SpeedRamp? {
        let length = end - start
        guard length >= 0.4 else { return nil }
        let turn = min(length / 4, 1.5)
        func points(_ list: (Double, Double)...) -> SpeedRamp { SpeedRamp(list.map { .init(time: $0.0, speed: $0.1) }) }
        switch self {
        case .easeIn: return points((start, speed), (start + 2 * turn, 1))
        case .easeOut: return points((end - 2 * turn, 1), (end, speed))
        case .slowMiddle, .fastMiddle:
            let middle = (start + end) / 2, half = length / 8
            return points((middle - half - turn, 1), (middle - half, speed), (middle + half, speed), (middle + half + turn, 1))
        }
    }
}

extension SpeedRamp {
    /// Adds a point, or changes the one that is there.
    public func setting(_ speed: Double, at time: Double, tolerance: Double = 0.02) -> SpeedRamp {
        var list = points
        if let i = list.indices.min(by: { abs(list[$0].time - time) < abs(list[$1].time - time) }), abs(list[i].time - time) <= tolerance {
            list[i].speed = speed
        } else { list.append(.init(time: time, speed: speed)) }
        return SpeedRamp(list, extras: extras)
    }

    /// Nil when no point is left.
    public func removing(_ index: Int) -> SpeedRamp? {
        guard points.indices.contains(index), points.count > 1 else { return nil }
        var list = points
        list.remove(at: index)
        return SpeedRamp(list, extras: extras)
    }

    /// Times the clip's own speed at source second `time`.
    public func speed(at time: Double) -> Double {
        guard let i = points.lastIndex(where: { $0.time <= time }) else { return points.first?.speed ?? 1 }
        guard i + 1 < points.count else { return points[i].speed }
        let (a, b) = (points[i], points[i + 1]), u = (time - a.time) / (b.time - a.time)
        return a.speed + (b.speed - a.speed) * u * u * (3 - 2 * u)
    }
}
