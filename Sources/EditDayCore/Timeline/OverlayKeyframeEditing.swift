import Foundation

/// Maps visible output time to the original overlay's local time, including trims and splits.
public struct OverlayKeyframeEditing: Sendable {
    public let start: Double
    public let end: Double
    public let offset: Double
    public let grid: FrameGrid

    public init(start: Double, end: Double, offset: Double, grid: FrameGrid) {
        self.start = start; self.end = end; self.offset = offset; self.grid = grid
    }

    public func localTime(frame: Int) -> Double? {
        let t = grid.seconds(frame)
        guard t >= start - 1e-9, t < end - 1e-9 else { return nil }
        return max(0, t - start + offset)
    }

    public func outputTime(_ key: OverlayKeyframe) -> Double { start + key.time - offset }

    public func visible(_ keys: [OverlayKeyframe]) -> [OverlayKeyframe] {
        KeyframeCurve.ordered(keys).filter { outputTime($0) >= start - 1e-9 && outputTime($0) < end - 1e-9 }
    }

    public func index(at time: Double, keys: [OverlayKeyframe]) -> Int? {
        KeyframeCurve.nearestIndex(at: time, keys: keys, tolerance: grid.seconds(1) / 2 + 1e-9)
    }

    public func setting(_ transform: OverlayTransform, at time: Double, keys: [OverlayKeyframe]) -> [OverlayKeyframe] {
        guard transform.isValid else { return keys }
        return KeyframeCurve.setting(at: time, keys: keys, tolerance: grid.seconds(1) / 2 + 1e-9,
            update: { var key = $0; key.transform = transform; return key },
            create: { OverlayKeyframe(time: $0, transform: transform) })
    }
}
