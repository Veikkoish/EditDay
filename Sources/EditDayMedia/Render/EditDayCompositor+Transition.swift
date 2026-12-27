import CoreImage
import EditDayCore

extension EditDayCompositor {
    /// The two sides of a join as one picture, on a clear canvas. A side that is nil is not shown. The sides are
    /// already placed; sizes are parts of the canvas, so a small preview and the export look the same.
    static func mixed(_ layer: TransitionLayer, _ look: TransitionLook, own: CIImage?, other: CIImage?, canvas: CGSize) -> CIImage? {
        let bounds = CGRect(origin: .zero, size: canvas), clear = CIImage(color: .clear).cropped(to: bounds)
        func full(_ image: CIImage?) -> CIImage { image?.cropped(to: bounds).composited(over: clear) ?? clear }
        guard layer.transition.kind != .dip else {
            let rgb = layer.transition.rgb, cover = CGFloat(look.cover)
            // Premultiplied: the colour lies over the picture and whatever is behind it.
            let color = CIImage(color: CIColor(red: rgb.red * cover, green: rgb.green * cover, blue: rgb.blue * cover, alpha: cover))
            return cover > 0 ? color.cropped(to: bounds).composited(over: full(own)) : own
        }
        let (before, after) = layer.entering ? (full(other), full(own)) : (full(own), full(other))
        switch layer.transition.kind {
        case .slide, .whip:
            let way = layer.transition.way, x: CGFloat = way == .left ? -1 : way == .right ? 1 : 0, y: CGFloat = way == .up ? 1 : way == .down ? -1 : 0
            // Whole pixels, so there is no see-through seam between the two.
            func moved(_ image: CIImage, _ part: Double) -> CIImage {
                image.transformed(by: CGAffineTransform(translationX: (x * canvas.width * part).rounded(), y: (y * canvas.height * part).rounded()))
            }
            let start = moved(before, look.shift)
            // Side by side: the second is always one canvas behind the first.
            let next = after.transformed(by: CGAffineTransform(translationX: start.extent.minX - x * canvas.width, y: start.extent.minY - y * canvas.height))
            let strip = next.composited(over: start)
            guard look.blur > 0 else { return strip.cropped(to: bounds) }
            let across = y == 0
            return strip.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: look.blur * (across ? canvas.width : canvas.height), kCIInputAngleKey: across ? 0 : Double.pi / 2,
            ]).cropped(to: bounds)
        default:
            return zoom(dissolved(before, after, look.mix), scale: look.zoom, canvas: canvas)
        }
    }

    /// Exactly one or the other at the ends.
    private static func dissolved(_ before: CIImage, _ after: CIImage, _ mix: Double) -> CIImage {
        guard mix > 0 else { return before }
        guard mix < 1 else { return after }
        return before.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: after, kCIInputTimeKey: mix])
            .cropped(to: before.extent)
    }
}
