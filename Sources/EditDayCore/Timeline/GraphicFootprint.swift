import Foundation

/// Where a cutaway graphic lands on the 9:16 canvas, for safe-zone checks and the app's preview flag.
public enum GraphicFootprint {
    /// Mirrors the compositor: scale about the box center, then move by x/y canvas fractions (positive y is down).
    public static func rect(_ box: NormalizedRect, _ t: OverlayTransform) -> NormalizedRect {
        let w = box.width * t.scale
        let h = box.height * t.scale
        return NormalizedRect(x: box.x + box.width / 2 - w / 2 + t.x, y: box.y + box.height / 2 - h / 2 + t.y, width: w, height: h)
    }
}

extension RenderTimeline.Cutaway {
    /// True for an untransformed full-frame cover graphic: a background that is meant to fill the screen.
    public func isBackground(transform t: OverlayTransform) -> Bool {
        placement.box == .full && placement.fit == .cover && t.isIdentity
    }

    /// True when nothing of the canvas shows around or through this graphic: a background, also when it is enlarged or moved.
    public func fillsCanvas(transform t: OverlayTransform) -> Bool {
        guard placement.box == .full, placement.fit == .cover, t.opacity >= 1 else { return false }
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
        return isBackground(transform: t) ? nil : GraphicFootprint.rect(placement.box, t)
    }
}
