import CoreGraphics
import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation

/// Adapts `CaptionRasterizer` to the compositor's `OverlayProvider`, which draws canvas-sized images at the
/// origin. Drawing and caching live in `CaptionRasterizer.canvasImage`.
final class CaptionOverlay: OverlayProvider {
    private let style: CaptionStyle
    private let rasterizer = CaptionRasterizer()

    init(style: CaptionStyle) { self.style = style }

    func captionImage(index: Int, text: String, canvas: CGSize) -> CGImage? {
        rasterizer.canvasImage(text: text, style: style, canvas: canvas)
    }
}
