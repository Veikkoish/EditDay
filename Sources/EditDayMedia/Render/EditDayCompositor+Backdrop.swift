import CoreImage
import EditDayCore

extension EditDayCompositor {
    /// The shorter side of the copy that is blurred. The same for a small preview and a 4K export, so both blur the same picture.
    private static let blurSide = 180.0

    /// A clip's own picture filling the canvas, blurred and a little darker, for around a picture that does not cover it. It is steadied,
    /// framed and graded like the clip, and stands still under its zoom. Made from a small copy, so it costs little.
    func blurredBackdrop(_ clip: MainClip, _ source: CIImage, strength: Double, steady: AffineMap?, _ frame: FrameContext) -> CIImage {
        let canvas = frame.canvas, down = Self.blurSide / min(canvas.width, canvas.height)
        let size = CGSize(width: max(1, (canvas.width * down).rounded()), height: max(1, (canvas.height * down).rounded()))
        let area = CGRect(origin: .zero, size: size)
        let picture = Self.upright(source, transform: clip.preferredTransform, naturalSize: clip.naturalSize, steady: steady)
        let placement = PicturePlacement(box: area, pictureSize: picture.extent.size, view: clip.blurFraming(at: frame.time, canvas: canvas) ?? CameraView())
        guard placement.isDrawable else { return CIImage(color: .black).cropped(to: frame.bounds) }
        // Averaged on the way down: skipped pixels would make fine detail flicker.
        var small = picture.clampedToExtent().transformed(by: placement.transform, highQualityDownsample: true).cropped(to: area)
        if let id = clip.cutID { small = Self.graded(small, by: frame.grades, of: GradeSet.key(cut: id), strokes: size.width * frame.whole.shorterSide / frame.whole.width) }
        let light = ClipBackdrop.brightness
        // Its edge pixels go on outside, or the blur would mix in darkness along the edges.
        return small.clampedToExtent().applyingGaussianBlur(sigma: ClipBackdrop.radius(strength) * Self.blurSide)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: light, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: light, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: light, w: 0),
            ])
            .cropped(to: area).clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: canvas.width / size.width, y: canvas.height / size.height)).cropped(to: frame.bounds)
    }
}
