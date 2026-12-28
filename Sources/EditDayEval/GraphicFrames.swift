import EditDayCore
import Foundation

/// Canvas frames of the graphics (cutaways) a platform's UI could cover, for `SafeZoneCheck`.
/// Full-frame, untransformed cutaways are backgrounds that are meant to fill the screen and are skipped.
public enum GraphicFrames {
    public static func frames(timeline: RenderTimeline) -> [CaptionFrame] {
        timeline.cutaways.flatMap { c -> [CaptionFrame] in
            let transforms = [c.transform] + (c.transformKeyframes ?? []).map { Optional($0.transform) }
            return transforms.compactMap { t -> CaptionFrame? in
                let t = t.flatMap { $0.isValid ? $0 : nil } ?? OverlayTransform()
                guard !c.isBackground(transform: t) else { return nil }
                return CaptionFrame(text: "graphic \(c.id)", start: c.outputStart, rect: c.split.map { rect(c.placement.box, t).clipped(to: $0.overlay) } ?? rect(c.placement.box, t))
            }
        }
    }

    static func rect(_ box: NormalizedRect, _ t: OverlayTransform) -> NormalizedRect { GraphicFootprint.rect(box, t) }
}
