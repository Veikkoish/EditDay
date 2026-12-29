import Foundation

/// The usual heights for a graphic.
public enum GraphicPlace: String, CaseIterable, Sendable { case top, middle, bottom }

/// Where a cutaway graphic lands on the canvas, for safe-zone checks and the app's preview flag.
public enum GraphicFootprint {
    /// What is free of phone buttons and titles above and below a graphic; in a shape without them, all but a margin.
    public static func edges(_ format: Format) -> ClosedRange<Double> { format.fillsPhone ? 0.12...0.8 : 0.05...0.95 }

    /// Whether it is small enough for top, middle and bottom to differ.
    public static func canPlace(_ box: NormalizedRect, _ t: OverlayTransform) -> Bool { box.height * t.scale <= 0.6 }

    /// `t` moved up or down so the graphic sits at `place`.
    public static func placed(_ box: NormalizedRect, _ t: OverlayTransform, at place: GraphicPlace, edges: ClosedRange<Double>) -> OverlayTransform {
        var moved = t
        let height = box.height * t.scale, centre = box.y + box.height / 2
        switch place {
        case .top: moved.y = edges.lowerBound + height / 2 - centre
        case .middle: moved.y = 0.5 - centre
        case .bottom: moved.y = edges.upperBound - height / 2 - centre
        }
        return moved
    }

    /// Where it sits now, nil when it is somewhere else.
    public static func place(_ box: NormalizedRect, _ t: OverlayTransform, edges: ClosedRange<Double>) -> GraphicPlace? {
        GraphicPlace.allCases.first { abs(placed(box, t, at: $0, edges: edges).y - t.y) < 0.002 }
    }

    /// Mirrors the compositor: scale about the box center, then move by x/y canvas fractions (positive y is down).
    public static func rect(_ box: NormalizedRect, _ t: OverlayTransform) -> NormalizedRect {
        let w = box.width * t.scale
        let h = box.height * t.scale
        return NormalizedRect(x: box.x + box.width / 2 - w / 2 + t.x, y: box.y + box.height / 2 - h / 2 + t.y, width: w, height: h)
    }

    /// Where `part` of a graphic, in fractions of its box, lands. The graphic is enlarged about the middle of its box, not of the part.
    public static func rect(_ part: NormalizedRect, of box: NormalizedRect, _ t: OverlayTransform) -> NormalizedRect {
        let whole = rect(box, t)
        return NormalizedRect(x: whole.x + part.x * whole.width, y: whole.y + part.y * whole.height,
                              width: part.width * whole.width, height: part.height * whole.height)
    }

    /// The upright frame around `rect`, a part of an overlay already moved and enlarged by `t`, once that is turned.
    public static func bounds(_ rect: NormalizedRect, of box: NormalizedRect, _ t: OverlayTransform, pivot: OverlayPivot?) -> NormalizedRect {
        guard t.rotation != 0 else { return rect }
        let pivot = pivot ?? OverlayPivot(), c = pivot.point(in: box, t)
        let corners = [(rect.x, rect.y), (rect.maxX, rect.y), (rect.x, rect.maxY), (rect.maxX, rect.maxY)].map {
            let turned = pivot.turned($0.0 - c.x, $0.1 - c.y, by: t.rotation)
            return (x: c.x + turned.x, y: c.y + turned.y)
        }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let (left, right, top, bottom) = (xs.min() ?? 0, xs.max() ?? 0, ys.min() ?? 0, ys.max() ?? 0)
        return NormalizedRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

extension RenderTimeline.Cutaway {
    /// True for an untransformed cover graphic that fills the screen, or its part of a split screen, as it is meant to.
    public func isBackground(transform t: OverlayTransform) -> Bool {
        (placement.box == .full || split != nil) && placement.fit == .cover && t.isIdentity
    }

    /// True when nothing of the canvas shows around or through this graphic: a background, also when it is enlarged or moved.
    public func fillsCanvas(transform t: OverlayTransform) -> Bool {
        guard placement.box == .full, placement.fit == .cover, t.opacity >= 1, t.rotation == 0 else { return false }
        let r = GraphicFootprint.rect(placement.box, t), slack = 1e-6
        return r.x <= slack && r.y <= slack && r.x + r.width >= 1 - slack && r.y + r.height >= 1 - slack
    }

    /// The canvas frame of this graphic at an output time, or nil when it is not showing or is a plain background.
    /// Keyframes are read at seconds since the graphic started.
    public func visibleFootprint(atOutput time: Double) -> NormalizedRect? {
        guard time >= outputStart, time < outputEnd else { return nil }
        let keys = (transformKeyframes ?? []).filter(\.isValid)
        let fallback = transform.flatMap { $0.isValid ? $0 : nil } ?? OverlayTransform()
        let t = keys.isEmpty ? fallback : OverlayKeyframe.value(at: time - outputStart, keys: keys, fallback: fallback)
        guard !isBackground(transform: t) else { return nil }
        let rect = GraphicFootprint.bounds(GraphicFootprint.rect(placement.box, t), of: placement.box, t, pivot: pivot)
        return split.map { rect.clipped(to: $0.overlay) } ?? rect
    }
}
