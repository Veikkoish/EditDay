import CoreGraphics
import EditDayCore
import EditDayGraphics

/// Caption frames as the renderer draws them, for the app's safe-zone outline.
public enum CaptionBounds {
    /// CANVAS-normalized (top-left origin) frame of each caption in `content.timeline.captions`
    /// (same order as `content.captions`).
    public static func normalized(content: SessionContent) -> [NormalizedRect] {
        normalized(timeline: content.timeline, style: content.inputs.style, placement: content.inputs.captionPlacement)
    }

    /// The one rasterize-and-normalize path, shared by the app and `eday eval`.
    static func normalized(timeline: RenderTimeline, style: CaptionStyle, placement: LayerPlacement) -> [NormalizedRect] {
        guard timeline.width > 0, timeline.height > 0 else { return [] }
        let canvas = CGSize(width: timeline.width, height: timeline.height)
        let rasterizer = CaptionRasterizer()
        return timeline.captions.map { caption in
            // An animated caption keeps one frame, whichever word is said.
            let f = timeline.animatedWords(of: caption).map {
                CaptionRasterizer.frame(text: caption.text, words: $0, style: style, placement: placement, canvas: canvas)
            } ?? rasterizer.render(text: caption.text, style: style, placement: placement, canvas: canvas).frame
            return NormalizedRect(x: f.minX / canvas.width, y: f.minY / canvas.height,
                                  width: f.width / canvas.width, height: f.height / canvas.height)
        }
    }
}
