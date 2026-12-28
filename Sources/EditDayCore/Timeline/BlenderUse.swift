import Foundation

/// Where the timeline shows a rendered Blender clip, and how clips move when the file is rendered again.
///
/// A file holds the part `recipe.start…recipe.end` of its shot, so `file time = shot time - recipe.start`. When a new
/// render starts elsewhere, everything measured in file time moves by the difference and shows the same moment.
public struct BlenderUse: Sendable, Equatable {
    /// File seconds on show.
    public var range: ClosedRange<Double>
    /// It runs past the end of the file and starts over, so it needs the whole shot.
    public var loops: Bool
    /// Earliest key or mark, in file seconds; nil without any.
    public var firstKey: Double?

    static let slack = 1e-3

    /// Every overlay and V1 clip that plays `source`.
    public static func all(of source: Source, project: Project, timeline: RenderTimeline) -> [BlenderUse] {
        var uses: [BlenderUse] = []
        for c in project.cutaways where c.kind == .video && c.asset == source.path {
            // Not on show (hidden, or its words are cut): keep what its anchors would need, as far as the file goes.
            let first = position(c), length = timeline.cutaways.first { $0.id == c.id }?.duration
            let last = first + (length ?? max(0, source.duration - first))
            let keys = (c.camera ?? []).map(\.time) + (c.transformKeyframes ?? []).map(\.time) + (c.highlights ?? []).map(\.start)
            uses.append(BlenderUse(range: first...max(first, last), loops: last > source.duration + slack,
                                   firstKey: keys.min().map { $0 + assetIn(c) }))
        }
        for cut in project.cuts where cut.source == source.id {
            uses.append(BlenderUse(range: cut.freeze.map { $0...$0 } ?? cut.in...max(cut.in, cut.out), loops: false,
                                   firstKey: cut.freeze != nil ? nil : ((cut.zoomKeyframes ?? []).map(\.sourceTime) + (cut.highlights ?? []).map(\.start)).min()))
        }
        return uses
    }

    /// Frames of the shot to render for `uses` with `handles` seconds to spare; the whole shot when nothing uses it.
    public static func frames(for uses: [BlenderUse], recipe: BlenderRecipe, fps: Double, handles: Double = 0.5) -> Range<Int> {
        let total = max(1, Int((recipe.duration * fps).rounded()))
        guard !uses.isEmpty, !uses.contains(where: \.loops) else { return 0..<total }
        var low = Double.infinity, high = 0.0
        for use in uses {
            low = min(low, use.range.lowerBound - handles, use.firstKey ?? .infinity)
            high = max(high, use.range.upperBound + handles)
        }
        let first = min(total - 1, max(0, Int(((low + recipe.start + slack) * fps).rounded(.down))))
        return first..<min(total, max(first + 1, Int(((high + recipe.start - slack) * fps).rounded(.up))))
    }

    static func assetIn(_ c: Cutaway) -> Double {
        let value = c.params?["in"]?.doubleValue ?? 0
        return value.isFinite ? max(0, value) : 0
    }

    /// First file second an overlay shows.
    public static func position(_ c: Cutaway) -> Double { assetIn(c) + max(0, c.mediaOffset) }
}

extension Cutaway {
    /// The overlay on a file that starts `shift` seconds later in the shot, showing the same moments. Nil when the new
    /// file starts after the overlay does.
    public func movedToFile(startingLater shift: Double) -> Cutaway? {
        guard abs(shift) > 1e-9 else { return self }
        let first = BlenderUse.position(self) - shift
        guard first >= -BlenderUse.slack else { return nil }
        var c = self
        let base = max(0, min(BlenderUse.assetIn(self) - shift, first))
        c.mediaOffset = max(0, first - base)
        c.stabilize?.hold = stabilize?.hold.map { max(0, $0 - shift) }
        var params = c.params?.objectValue ?? [:]
        params["in"] = base > 1e-9 ? .number(base) : nil
        c.params = params.isEmpty ? nil : .object(params)
        // Keys and marks count from `params.in`.
        let moved = c.mediaOffset - max(0, mediaOffset)
        guard abs(moved) > 1e-9 else { return c }
        c.transformKeyframes = transformKeyframes.map { keys in
            KeyframeCurve.shifted(keys, by: moved, time: \.time) { OverlayKeyframe(time: 0, transform: OverlayKeyframe.value(at: $0, keys: keys)) }
        }
        c.camera = camera.map { keys in
            KeyframeCurve.shifted(keys, by: moved, time: \.time) { at in
                CameraKeyframe.value(at: at, keys: keys).map { CameraKeyframe(time: 0, view: $0) }
            }
        }
        c.highlights = highlights?.compactMap { $0.moved(by: moved) }
        return c
    }
}

extension Cut {
    /// `Cutaway.movedToFile` for a V1 clip.
    public func movedToFile(startingLater shift: Double) -> Cut? {
        guard abs(shift) > 1e-9 else { return self }
        guard self.in - shift >= -BlenderUse.slack else { return nil }
        var c = self
        c.in = max(0, self.in - shift)
        c.out -= shift
        c.highlights = highlights?.compactMap { $0.moved(by: -shift) }
        c.stabilize?.hold = stabilize?.hold.map { max(0, $0 - shift) }
        c.ramp = ramp.map { SpeedRamp($0.points.map { .init(time: $0.time - shift, speed: $0.speed) }, extras: $0.extras) }
        c.zoomKeyframes = zoomKeyframes.map { keys in
            KeyframeCurve.shifted(keys, by: -shift, time: \.sourceTime) { ZoomKeyframe(sourceTime: 0, scale: ZoomKeyframe.scale(at: $0, keys: keys)) }
        }
        return c
    }
}

extension KeyframeCurve {
    /// Keys moved by `delta`. Keys that would land before 0 become one at 0 with the value the curve had there.
    static func shifted<K: TimedKeyframe>(_ keys: [K], by delta: Double, time: WritableKeyPath<K, Double>,
                                          atZero: (Double) -> K?) -> [K] {
        var moved = keys.map { key in
            var key = key
            key[keyPath: time] += delta
            return key
        }
        guard moved.contains(where: { $0.keyTime < 0 }) else { return moved }
        moved.removeAll { $0.keyTime < 0 }
        if moved.first(where: { $0.keyTime == 0 }) == nil, let first = atZero(-delta) { moved.insert(first, at: 0) }
        return moved
    }
}
