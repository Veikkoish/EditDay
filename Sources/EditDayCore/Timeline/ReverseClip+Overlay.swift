import Foundation

/// What a reversed overlay does with the settings that count from its own clock (`mediaOffset` + time shown).
/// Settings on the picture (camera, highlights) run backwards with the footage; those on the canvas
/// (transform keys) stay where they are on the timeline. Slow push has no keys to move, so its clip keeps its
/// clock where the footage allows it.
extension ReverseClip {
    /// Where the overlay's media starts so that the frame at `assetIn` + `offset` shows first.
    /// `period` is the loop length of an overlay that loops.
    public static func placement(_ c: RenderTimeline.Cutaway, assetIn: Double, offset: Double,
                                 period: Double?) -> (assetIn: Double, offset: Double) {
        if let period {
            // The same frame plays whole loops later, which leaves room for keys that would land before zero.
            let sum = c.mediaOffset + c.duration + offset, shift = offset - c.mediaOffset
            let camera = (c.camera ?? []).map { sum - $0.time }
            let transform = (c.transformKeyframes ?? []).map { $0.time + shift }
            let marks = (c.highlights ?? []).map { sum - ($0.end ?? $0.start) }
            let missing = -min(0, (camera + transform + marks).min() ?? 0)
            guard period > 0, missing > 1e-6 else { return (assetIn, offset) }
            return (assetIn, offset + (missing / period - 1e-6).rounded(.up) * period)
        }
        guard c.motion != nil else { return (assetIn, offset) }
        let first = assetIn + offset, kept = min(c.mediaOffset, first)
        return (first - kept, kept)
    }

    /// Moves the clip's clock to `offset` and mirrors its timing around the `duration` seconds it shows.
    public static func mirrorTiming(_ c: inout Cutaway, to offset: Double, duration: Double) {
        let old = c.mediaOffset, shift = offset - old
        c.mediaOffset = offset
        /// Old and new clock times of the same shown frame add up to this.
        let sum = old + duration + offset
        if let keys = c.transformKeyframes, shift != 0 {
            c.transformKeyframes = shifted(KeyframeCurve.ordered(keys), by: shift)
        }
        if let keys = c.camera { c.camera = mirrored(KeyframeCurve.ordered(keys), around: sum) }
        if let marks = c.highlights {
            c.highlights = marks.compactMap { mirrored($0, shown: old...(old + duration), shift: shift, around: sum) }
        }
    }

    private static func shifted(_ keys: [OverlayKeyframe], by shift: Double) -> [OverlayKeyframe] {
        let moved = keys.map { key in var k = key; k.time += shift; return k }
        return fromZero(moved) { time, interpolation in
            OverlayKeyframe(time: time, transform: OverlayKeyframe.value(at: time - shift, keys: keys), interpolation: interpolation)
        }
    }

    private static func mirrored(_ keys: [CameraKeyframe], around sum: Double) -> [CameraKeyframe] {
        let turned = turned(keys, same: { $0.view == $1.view }) { key, time, interpolation in
            CameraKeyframe(time: sum - key.time + time, view: key.view, interpolation: interpolation)
        }
        return fromZero(turned) { time, interpolation in
            CameraKeyframe(time: time, view: CameraKeyframe.value(at: sum - time, keys: keys) ?? CameraView(),
                           interpolation: interpolation)
        }
    }

    /// Keys cannot stand before zero. The part of a move that starts there is kept by sampling it: the rest of an
    /// eased curve is not an eased curve itself, so it becomes short linear steps.
    private static func fromZero<K: TimedKeyframe>(_ keys: [K], sample: (Double, KeyframeInterpolation) -> K) -> [K] {
        guard let cut = keys.last(where: { $0.keyTime < 0 }) else { return keys }
        let rest = keys.filter { $0.keyTime >= 0 }
        guard let next = rest.first else { return [sample(0, cut.interpolation)] }
        guard next.keyTime > 1e-6 else { return rest }
        guard cut.interpolation == .smooth else { return [sample(0, cut.interpolation)] + rest }
        return (0..<8).map { sample(next.keyTime * Double($0) / 8, .linear) } + rest
    }

    static func mirrored(_ mark: PictureHighlight, shown: ClosedRange<Double>, shift: Double,
                                 around sum: Double) -> PictureHighlight? {
        var out = mark
        // The path belongs to the picture, so it always runs backwards with it.
        out.path = mark.path?.mirrored(around: sum)
        let fromStart = mark.start <= shown.lowerBound + 1e-6
        let toEnd = mark.end.map { $0 >= shown.upperBound - 1e-6 } ?? true
        if fromStart && toEnd {
            // On screen the whole time: it still draws on at the start and stays.
            out.start = max(0, mark.start + shift)
            out.end = mark.end.map { $0 + shift }
        } else {
            out.start = max(0, sum - (mark.end ?? shown.upperBound))
            // A mark that was already there at the start now stays to the end, without fading out.
            let clear = mark.start < shown.lowerBound - PictureHighlight.fadeOut
            out.end = fromStart && !clear ? nil : sum - mark.start
        }
        if let end = out.end, end <= out.start { return nil }
        return out
    }
}
