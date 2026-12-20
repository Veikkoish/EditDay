import Foundation

/// Maps frame-grid edits to source-time keys so keys survive moving, retiming and splitting a clip.
public enum ZoomKeyframeEditing {
    public static func sourceTime(frame: Int, entry: TimelineMap.Entry, grid: FrameGrid) -> Double? {
        let t = grid.seconds(frame)
        guard t >= entry.outputStart - 1e-9, t < entry.outputEnd - 1e-9 else { return nil }
        return entry.source(atOutput: t)
    }

    /// The key nearest this frame, within half a timeline frame.
    public static func keyIndex(at sourceTime: Double, keys: [ZoomKeyframe], speed: Double, grid: FrameGrid) -> Int? {
        let tolerance = grid.seconds(1) * speed / 2 + 1e-9
        return KeyframeCurve.nearestIndex(at: sourceTime, keys: keys, tolerance: tolerance)
    }

    public static func setting(_ scale: Double, at time: Double, keys: [ZoomKeyframe],
                               speed: Double, grid: FrameGrid) -> [ZoomKeyframe] {
        guard time.isFinite, time >= 0, scale.isFinite, ZoomKeyframe.scaleRange.contains(scale) else { return keys }
        return KeyframeCurve.setting(at: time, keys: keys, tolerance: grid.seconds(1) * speed / 2 + 1e-9,
            update: { var key = $0; key.scale = scale; return key },
            create: { ZoomKeyframe(sourceTime: $0, scale: scale) })
    }

    public static func visible(_ keys: [ZoomKeyframe], in entry: TimelineMap.Entry) -> [ZoomKeyframe] {
        ZoomKeyframe.ordered(keys).filter { $0.sourceTime >= entry.sourceIn - 1e-9 && $0.sourceTime < entry.sourceOut - 1e-9 }
    }
}
