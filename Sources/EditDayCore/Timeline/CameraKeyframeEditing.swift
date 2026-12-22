import Foundation

/// Edits camera keys of one visible overlay clip, on the same time mapping as `OverlayKeyframeEditing`.
public struct CameraKeyframeEditing: Sendable {
    public let clip: OverlayKeyframeEditing

    public init(clip: OverlayKeyframeEditing) { self.clip = clip }

    private var tolerance: Double { clip.grid.seconds(1) / 2 + 1e-9 }

    /// Local time of the clip's first and last visible frame; nil when it is shorter than two frames.
    public var visibleRange: ClosedRange<Double>? {
        let length = clip.end - clip.start - clip.grid.seconds(1)
        return length > 1e-9 ? clip.offset...(clip.offset + length) : nil
    }

    public func outputTime(_ local: Double) -> Double { clip.start + local - clip.offset }

    public func visible(_ keys: [CameraKeyframe]) -> [CameraKeyframe] {
        KeyframeCurve.ordered(keys).filter {
            outputTime($0.time) >= clip.start - 1e-9 && outputTime($0.time) < clip.end - 1e-9
        }
    }

    public func index(at time: Double, keys: [CameraKeyframe]) -> Int? {
        KeyframeCurve.nearestIndex(at: time, keys: keys, tolerance: tolerance)
    }

    /// The keys (of an ordered path) that make up the stop at `time`: a held stop is two or more neighbours with the same
    /// view, from arriving to leaving. The path's last key counts alone, so a stop just added as a copy of the view
    /// before it can be moved away from it. Nil between stops.
    public func stop(at time: Double, keys: [CameraKeyframe]) -> ClosedRange<Int>? {
        let exact = index(at: time, keys: keys)
        if let exact, exact == keys.count - 1 { return exact...exact }
        guard var first = exact ?? keys.lastIndex(where: { $0.time <= time }) else { return nil }
        let view = keys[first].view
        var last = first
        while first > 0, keys[first - 1].view == view { first -= 1 }
        while last + 1 < keys.count, keys[last + 1].view == view { last += 1 }
        return exact != nil || time <= keys[last].time ? first...last : nil
    }

    /// Looks at `view` from the inspector. Without a move (no key or one) it is the view of the whole clip, wherever the
    /// playhead is. In a move it changes the whole stop at `time`, or adds one there; nil (playhead off the clip) does nothing.
    public func looking(at view: CameraView, time: Double?, keys: [CameraKeyframe]) -> [CameraKeyframe] {
        let ordered = KeyframeCurve.ordered(keys)
        guard view.isValid else { return keys }
        guard ordered.count > 1 else {
            var key = ordered.first ?? CameraKeyframe(time: max(0, clip.offset), view: view)
            key.view = view
            return [key]
        }
        guard let time else { return keys }
        guard let stop = stop(at: time, keys: ordered) else { return addingStop(view, at: time, keys: ordered) }
        var result = ordered
        for i in stop { result[i].view = view }
        return result
    }

    /// Puts a stop at `time`, or changes the one that is there.
    public func addingStop(_ view: CameraView, at time: Double, keys: [CameraKeyframe]) -> [CameraKeyframe] {
        guard view.isValid else { return keys }
        return KeyframeCurve.setting(at: time, keys: keys, tolerance: tolerance,
            update: { var key = $0; key.view = view; return key },
            create: { CameraKeyframe(time: $0, view: view) })
    }

    /// Moves the key at local time `from` to the frame nearest `output`, kept inside the visible clip.
    /// A move onto another key (or of a key that is not there) changes nothing.
    public func moving(from: Double, toOutput output: Double, keys: [CameraKeyframe]) -> [CameraKeyframe] {
        var result = KeyframeCurve.ordered(keys)
        // The transform keys own the snapping rules; only the times matter here.
        let times = result.map { OverlayKeyframe(time: $0.time, transform: OverlayTransform()) }
        let moved = clip.moving(from: from, toOutput: output, keys: times).map(\.time)
        guard let index = result.firstIndex(where: { abs($0.time - from) < 1e-6 }),
              let target = moved.first(where: { time in !times.contains { $0.time == time } }) else { return keys }
        result[index].time = target
        return KeyframeCurve.ordered(result)
    }

    /// Keys as places the camera visits: neighbours with the same view are one stop with a hold.
    public static func stops(_ keys: [CameraKeyframe]) -> [CameraStop] {
        var stops: [CameraStop] = []
        for key in KeyframeCurve.ordered(keys) {
            if let last = stops.last, last.view == key.view {
                stops[stops.count - 1].hold = key.time - last.time
            } else {
                stops.append(CameraStop(time: key.time, view: key.view))
            }
        }
        return stops
    }
}

extension PictureHighlight.Shape {
    public var title: String {
        switch self {
        case .ellipse: "Circle"
        case .box: "Box"
        case .underline: "Underline"
        case .spotlight: "Spotlight"
        }
    }
}

extension PictureHighlight {
    /// Smallest side of a mark, as a fraction of the picture.
    public static let minSide = 0.01

    /// A box in the middle of what the camera sees, about half as wide, square on screen (an underline is flat).
    public static func centered(_ shape: Shape, in view: CameraView, pictureAspect: Double, frameAspect: Double) -> NormalizedRect {
        let seen = view.visible(pictureAspect: pictureAspect, frameAspect: frameAspect)
        let width = max(minSide, min(1, seen.width) * 0.5)
        let square = width * (pictureAspect > 0 ? pictureAspect : 1)
        let height = max(minSide, min(square * (shape == .underline ? 0.2 : 1), min(1, seen.height) * 0.5))
        return NormalizedRect(x: view.x - width / 2, y: view.y - height / 2, width: width, height: height).keptInside()
    }

    public func moved(dx: Double, dy: Double) -> Self {
        var mark = self
        mark.rect = NormalizedRect(x: rect.x + dx, y: rect.y + dy, width: rect.width, height: rect.height).keptInside()
        return mark
    }

    /// Drags the lower-right corner; the upper-left one stays.
    public func resized(dx: Double, dy: Double) -> Self {
        var mark = self
        mark.rect.width = max(Self.minSide, min(rect.width + dx, max(Self.minSide, 1 - rect.x)))
        mark.rect.height = max(Self.minSide, min(rect.height + dy, max(Self.minSide, 1 - rect.y)))
        return mark
    }
}

extension NormalizedRect {
    /// Shifted (not resized) onto the 0…1 square; a side longer than it is centered.
    fileprivate func keptInside() -> Self {
        func keep(_ origin: Double, _ side: Double) -> Double { side >= 1 ? (1 - side) / 2 : min(max(0, origin), 1 - side) }
        return Self(x: keep(x, width), y: keep(y, height), width: width, height: height)
    }
}
