import AVFoundation
import CoreImage
import EditDayCore
import Foundation

/// Where a picture lands in its cutaway box: the one mapping used for the picture and for the marks on it.
struct PicturePlacement: Equatable {
    /// CI canvas space (bottom-left origin).
    let box: CGRect
    /// The upright, cropped picture's size in any unit; only its aspect matters.
    let pictureSize: CGSize
    let view: CameraView

    var isDrawable: Bool {
        box.width > 0 && box.height > 0 && pictureSize.width > 0 && pictureSize.height > 0 && view.zoom > 0
    }

    /// Canvas pixels per picture unit: cover fit × zoom.
    var scale: Double {
        max(box.width / pictureSize.width, box.height / pictureSize.height) * view.zoom
    }

    /// Picture units with a bottom-left origin → canvas (CI space). The view's point lands on the box center and the
    /// picture is mirrored and turned clockwise about it.
    var transform: CGAffineTransform {
        CGAffineTransform(translationX: -view.x * pictureSize.width, y: -(1 - view.y) * pictureSize.height)
            .concatenating(CGAffineTransform(scaleX: view.flipX ? -scale : scale, y: view.flipY ? -scale : scale))
            .concatenating(CGAffineTransform(rotationAngle: -view.rotation * .pi / 180))
            .concatenating(CGAffineTransform(translationX: box.midX, y: box.midY))
    }
}

extension EditDayCompositor {
    /// The picture of a cutaway with a camera path or highlights, marks included, not yet cropped to `box`.
    /// Without a path the picture is drawn by `plainPicture`, so highlights alone never change its pixels.
    func markedPicture(_ cutaway: CutawayLayer, box: CGRect, request: AVAsynchronousVideoCompositionRequest,
                       renderID: UUID, canvas: CGSize, grades: GradeSet, steady: AffineMap?) -> CIImage? {
        let time = request.compositionTime
        var image: CIImage
        let placement: PicturePlacement
        if let view = cutaway.cameraView(at: time) {
            guard let (raw, rect) = rawPicture(cutaway, request: request, renderID: renderID, canvas: canvas, steady: steady),
                  rect.width > 0, rect.height > 0, box.width > 0, box.height > 0 else { return nil }
            placement = PicturePlacement(box: box, pictureSize: rect.size,
                                         view: view.clamped(pictureAspect: rect.width / rect.height,
                                                            frameAspect: box.width / box.height))
            let scale = max(box.width / rect.width, box.height / rect.height)
            let graded = Self.graded(raw, cutaway, grades, canvas: canvas, scale: scale)
            image = Self.draw(graded, picture: rect, placement: placement, bleed: cutaway.isCroppedVideo ? 2 : 0)
        } else {
            guard let plain = plainPicture(cutaway, box: box, request: request, renderID: renderID, canvas: canvas, grades: grades, steady: steady),
                  let size = pictureSize(cutaway, plain: plain) else { return nil }
            // The slow push is a zoom about the box center, so the marks stay on their subject.
            placement = PicturePlacement(box: box, pictureSize: size, view: CameraView(zoom: cutaway.scale(at: time)))
            image = plain
        }
        return drawMarks(cutaway.highlights, at: cutaway.localTime(at: time), on: image, box: box, placement: placement,
                         renderID: renderID, clip: cutaway.id, canvas: canvas, steady: steady.map { $0.within(cutaway.crop ?? .full) })
    }

    /// Marks of a V1 clip, under graphics and captions. `view` is what the canvas shows of the picture, `zoom` the clip's own
    /// zoom about the middle of that.
    func clipMarks(_ shown: MainClip, on image: CIImage, time: CMTime, zoom: Double, canvas: CGSize, whole: CGSize, renderID: UUID,
                   steady: AffineMap?, view: CameraView? = nil) -> CIImage {
        guard !shown.highlights.isEmpty, let cut = shown.cutID else { return image }
        let bounds = CGRect(origin: .zero, size: canvas)
        var seen = view ?? CameraView()
        seen.zoom *= zoom
        let placement = PicturePlacement(box: bounds, pictureSize: shown.uprightSize, view: seen)
        return drawMarks(shown.highlights, at: shown.cutTime(at: time), on: image, box: bounds, placement: placement,
                         renderID: renderID, clip: GradeSet.key(cut: cut), canvas: whole, steady: steady)
    }

    /// `marks` over a picture that `placement` puts on the canvas. `local` is the time on the marks' own clock.
    private func drawMarks(_ marks: [PictureHighlight], at local: Double, on picture: CIImage, box: CGRect, placement: PicturePlacement,
                           renderID: UUID, clip: String, canvas: CGSize, steady: AffineMap?) -> CIImage {
        var image = picture
        let shown = marks.compactMap { mark in mark.state(at: local).map { (mark, $0) } }
        // Spotlights first: they dim the picture, never another mark's stroke.
        for (mark, state) in shown.filter({ $0.0.shape == .spotlight }) + shown.filter({ $0.0.shape != .spotlight }) {
            let key = MarkKey(renderID: renderID, clip: clip, mark: mark.id)
            guard let layer = markLayer(mark, state: state, map: steady.map(mark.map(at: local).then) ?? mark.map(at: local), key: key, placement: placement, canvas: canvas)
            else { continue }
            // Atop: a spotlight leaves the see-through parts of an alpha video alone.
            image = mark.shape == .spotlight
                ? layer.applyingFilter("CISourceAtopCompositing",
                                       parameters: [kCIInputBackgroundImageKey: image.cropped(to: box)])
                : layer.composited(over: image)
        }
        return image
    }

    /// The upright picture at its own pixels and the (possibly fractional) part of it that is the cropped picture.
    private func rawPicture(_ cutaway: CutawayLayer, request: AVAsynchronousVideoCompositionRequest, renderID: UUID,
                            canvas: CGSize, steady: AffineMap?) -> (image: CIImage, rect: CGRect)? {
        switch cutaway.source {
        case .still:
            guard let still = cachedLayer(.picture(cutaway.id), renderID: renderID, canvas: canvas, placed: false, make: {
                // Camera stills are large: keep only this one while it is loaded, and those shown together with it.
                dropPictures(renderID: renderID, keeping: request)
                return $0.still(cutawayID: cutaway.id, canvas: canvas)
            }) else { return nil }
            return (still, still.extent)
        case .video(let trackID, let transform, let naturalSize, let alpha):
            guard var frame = picture(trackID, request) else { return nil }
            if alpha == .straight { frame = frame.premultiplyingAlpha() }
            let image = Self.upright(frame, transform: transform, naturalSize: naturalSize, steady: steady)
            let size = image.extent.size, crop = cutaway.crop ?? .full
            return (image, CGRect(x: crop.x * size.width, y: (1 - crop.maxY) * size.height,
                                  width: crop.width * size.width, height: crop.height * size.height))
        }
    }

    /// Forgets the camera pictures of overlays not shown now; with `stills`, the plain ones too.
    func dropPictures(renderID: UUID, keeping request: AVAsynchronousVideoCompositionRequest, stills: Bool = false) {
        let shown = Set((request.videoCompositionInstruction as? EditDayInstruction)?.cutaways.map(\.id) ?? [])
        state.withLock { s in
            s.layers = s.layers.filter { key, _ in
                guard key.renderID == renderID else { return true }
                switch key.layer {
                case .picture(let id): return shown.contains(id)
                case .still(let id): return !stills || shown.contains(id)
                default: return true
                }
            }
        }
    }

    /// Size (aspect) of the upright, cropped picture behind `plainPicture`.
    private func pictureSize(_ cutaway: CutawayLayer, plain: CIImage) -> CGSize? {
        guard case .video(_, let t, let natural, _) = cutaway.source else { return plain.extent.size }
        let size = CGRect(origin: .zero, size: natural).applying(t).size
        let crop = cutaway.crop ?? .full
        return CGSize(width: size.width * crop.width, height: size.height * crop.height)
    }

    /// Draws the part `picture` of `image` through the camera. Beyond its edges the outermost pixels continue, so a
    /// white sheet stays white. The clamp comes before the one transform, so the picture is sampled only once.
    /// `bleed` pixels just inside the picture are left out too: where a crop cuts through video, chroma subsampling
    /// has mixed in color from the other side of the cut.
    static func draw(_ image: CIImage, picture: CGRect, placement: PicturePlacement, bleed: Double = 0) -> CIImage {
        guard placement.isDrawable else { return image }
        // Whole pixels inside the crop: a partly covered edge pixel would smear see-through or foreign color.
        let minX = (picture.minX + bleed - 1e-6).rounded(.up), minY = (picture.minY + bleed - 1e-6).rounded(.up)
        let solid = CGRect(x: minX, y: minY,
                           width: max(1, (picture.maxX - bleed + 1e-6).rounded(.down) - minX),
                           height: max(1, (picture.maxY - bleed + 1e-6).rounded(.down) - minY))
        let toCanvas = CGAffineTransform(translationX: -picture.minX, y: -picture.minY)
            .concatenating(placement.transform)
        return image.cropped(to: solid).clampedToExtent()
            .transformed(by: toCanvas, highQualityDownsample: true)
            .cropped(to: placement.box.integral)
    }
}
