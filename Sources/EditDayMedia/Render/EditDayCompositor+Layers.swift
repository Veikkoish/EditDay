import AVFoundation
import CoreImage
import EditDayCore
import Foundation

extension EditDayCompositor {
    /// The caption whose half-open [start, end) contains the exact frame time, drawn into its frame.
    func captionLayer(_ instruction: EditDayInstruction, time: CMTime, canvas: CGSize) -> CIImage? {
        guard let span = instruction.captions.first(where: { $0.contains(time) }) else { return nil }
        guard let words = span.words else {
            return cachedLayer(.caption(span.index), renderID: instruction.renderID, canvas: canvas) {
                $0.caption(index: span.index, text: span.text, canvas: canvas)
            }
        }
        var image: CIImage?
        for (part, scale) in CaptionMoment.parts(words, start: span.start.seconds, look: instruction.captionLook, at: time.seconds) {
            guard let picture = cachedLayer(.captionPart(span.index, part), renderID: instruction.renderID, canvas: canvas, make: {
                $0.caption(index: span.index, text: span.text, words: words, part: part, canvas: canvas)
            }) else { continue }
            let layer = scale == 1 ? picture : Self.scaled(picture, scale)
            image = image.map { layer.composited(over: $0) } ?? layer
        }
        return image
    }

    private static func scaled(_ image: CIImage, _ scale: Double) -> CIImage {
        let x = image.extent.midX, y = image.extent.midY
        return image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x * (1 - scale), ty: y * (1 - scale)))
    }

    /// A video has hundreds of captions, some with a picture per word. Only those near the playhead stay in memory.
    static let keptCaptions = 48

    static func dropFarCaptions(_ layers: inout [CacheKey: CIImage?], around key: CacheKey) {
        guard let here = key.layer.caption, layers.count(where: { $0.key.layer.caption != nil }) > keptCaptions else { return }
        layers = layers.filter { entry in entry.key.layer.caption.map { abs($0 - here) <= 2 && entry.key.renderID == key.renderID } ?? true }
    }

    /// The cutaway frame: (video) cropped to `cutaway.crop` in the upright frame, cover-fit into its box, slow push applied per frame (never cached), cropped to the box.
    /// Nil when the video frame or the still is unavailable, so the A roll shows through.
    func cutawayImage(_ cutaway: CutawayLayer, request: AVAsynchronousVideoCompositionRequest, renderID: UUID,
                      canvas: CGSize, grades: GradeSet, steady: SteadySet) -> CIImage? {
        let box = cutaway.split == nil ? Self.ciRect(cutaway.box, canvas: canvas) : Self.pixels(cutaway.box, canvas: canvas)
        let moved = steady.map(cutaway, at: request.compositionTime)
        let live = LivePictures.current(renderID, cutaway.id)
        let picture: CIImage?
        if let own = live?.image {
            let frame = CGRect(x: box.minX, y: canvas.height - box.maxY, width: box.width, height: box.height)
            picture = Self.graded(Self.place(OverlayImage(image: own, frame: frame), canvas: canvas), cutaway, grades, canvas: canvas)
        } else if cutaway.camera.isEmpty && cutaway.highlights.isEmpty {
            picture = plainPicture(cutaway, box: box, request: request, renderID: renderID, canvas: canvas, grades: grades, steady: moved)
        } else {
            picture = markedPicture(cutaway, box: box, request: request, renderID: renderID, canvas: canvas, grades: grades, steady: moved)
        }
        guard let image = picture else { return nil }
        let fade = cutaway.fades?.gain(at: (request.compositionTime - cutaway.start).seconds,
                                      duration: (cutaway.end - cutaway.start).seconds) ?? 1
        return Self.transformedOverlay(image.cropped(to: box), box: box,
                                       transform: live?.transform ?? cutaway.transform(at: request.compositionTime),
                                       canvas: canvas, pivot: cutaway.pivot, fade: fade,
                                       look: cutaway.look(at: request.compositionTime), hasBackdrop: cutaway.hasBackdrop,
                                       seenIn: cutaway.split == nil ? nil : box)
    }

    /// The cover-fit picture with its slow push, not yet cropped to `box`.
    func plainPicture(_ cutaway: CutawayLayer, box: CGRect, request: AVAsynchronousVideoCompositionRequest,
                      renderID: UUID, canvas: CGSize, grades: GradeSet, steady moved: AffineMap?) -> CIImage? {
        var image: CIImage
        switch cutaway.source {
        case .still:
            guard let still = cachedLayer(.still(cutaway.id), renderID: renderID, canvas: canvas, make: {
                // In 4K a photo is 50 MB. An export never comes back to one, so only those on screen are kept.
                if ExportSize.isLarge(canvas) { dropPictures(renderID: renderID, keeping: request, stills: true) }
                return $0.still(cutawayID: cutaway.id, canvas: canvas)
            }) else { return nil }
            image = still
        case .video(let trackID, let transform, let naturalSize, let alpha):
            guard var frame = picture(trackID, request) else { return nil }
            if alpha == .straight { frame = frame.premultiplyingAlpha() }
            image = Self.fill(frame, transform: transform, naturalSize: naturalSize, into: box, crop: cutaway.crop, steady: moved)
        }
        image = Self.graded(image, cutaway, grades, canvas: canvas)
        let scale = cutaway.scale(at: request.compositionTime)
        if scale != 1 {
            let cx = box.midX, cy = box.midY
            image = image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                            tx: cx - scale * cx, ty: cy - scale * cy))
        }
        return image
    }

    /// Transform a completed, cropped layer. Positive Y moves down in the editor's top-left canvas space. `look` comes on top, and
    /// may go past the limits of a transform. While it moves, a backdrop that covers the canvas at rest goes on covering it.
    /// It turns last, about `pivot`. `part`: what it is seen in, when that is not the whole canvas.
    static func transformedOverlay(_ image: CIImage, box: CGRect, transform: OverlayTransform?, canvas: CGSize, pivot: OverlayPivot? = nil, fade: Double = 1,
                                   look: OverlayLook = .rest, hasBackdrop: Bool = false, seenIn part: CGRect? = nil) -> CIImage {
        let bounds = part ?? CGRect(origin: .zero, size: canvas)
        let transform = transform.flatMap { $0.isValid ? $0 : nil } ?? OverlayTransform()
        let opacity = transform.opacity * min(1, max(0, fade)) * look.opacity
        guard !transform.isIdentity || opacity != 1 || look != .rest else { return image }
        let scale = transform.scale * look.scale
        guard scale > 1e-3 else { return CIImage.empty() }
        let covers = hasBackdrop && (look != .rest || transform.rotation != 0)
            && resting(box, transform, canvas).insetBy(dx: -0.5, dy: -0.5).contains(bounds)
        let image = covers ? image.clampedToExtent() : image
        var affine = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: box.midX * (1 - scale) + (transform.x + look.x) * canvas.width,
            ty: box.midY * (1 - scale) - (transform.y + look.y) * canvas.height)
        if transform.rotation != 0 {
            let pivot = pivot ?? OverlayPivot()
            let at = CGPoint(x: box.minX + pivot.x * box.width, y: box.maxY - pivot.y * box.height).applying(affine)
            // Core Image's y points up, so clockwise is negative.
            affine = affine.concatenating(CGAffineTransform(translationX: -at.x, y: -at.y))
                .concatenating(CGAffineTransform(rotationAngle: -transform.rotation * .pi / 180))
                .concatenating(CGAffineTransform(translationX: at.x, y: at.y))
        }
        // Much smaller for a moment: without this, fine detail flickers.
        var result = look.scale < 1 ? image.transformed(by: affine, highQualityDownsample: true) : image.transformed(by: affine)
        if opacity != 1 {
            result = result.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)
            ])
        }
        return result.cropped(to: bounds)
    }

    private static func resting(_ box: CGRect, _ t: OverlayTransform, _ canvas: CGSize) -> CGRect {
        CGRect(x: box.midX - box.width * t.scale / 2 + t.x * canvas.width, y: box.midY - box.height * t.scale / 2 - t.y * canvas.height,
               width: box.width * t.scale, height: box.height * t.scale)
    }

    /// Provider image for `layer`, placed on the canvas; cached per (render, registration, layer, canvas).
    /// `placed: false` keeps the image at its own pixels, for the camera to draw.
    func cachedLayer(_ layer: Layer, renderID: UUID, canvas: CGSize, placed inFrame: Bool = true,
                             make: (any LayerProvider) -> OverlayImage?) -> CIImage? {
        guard let entry = OverlayRegistry.entry(for: renderID) else {
            // Unregistered (or not yet registered): drop anything cached for this render, cache nothing.
            state.withLock {
                $0.layers = $0.layers.filter { $0.key.renderID != renderID }
                $0.marks = $0.marks.filter { $0.key.renderID != renderID }
            }
            return nil
        }
        let key = CacheKey(renderID: renderID, generation: entry.generation, layer: layer,
                           width: Int(canvas.width.rounded()), height: Int(canvas.height.rounded()))
        if let cached = state.withLock({ $0.layers[key] }) { return cached }
        let placed = make(entry.provider).map { inFrame ? Self.place($0, canvas: canvas) : CIImage(cgImage: $0.image) }
        state.withLock { s in
            // Entries from an older registration of this render id are stale.
            s.layers = s.layers.filter { $0.key.renderID != renderID || $0.key.generation == entry.generation }
            Self.dropFarCaptions(&s.layers, around: key)
            s.layers[key] = .some(placed)
        }
        return placed
    }

    /// Draws `overlay.image` scaled into `overlay.frame` (canvas pixels, top-left origin) in CI space.
    static func place(_ overlay: OverlayImage, canvas: CGSize) -> CIImage {
        let image = CIImage(cgImage: overlay.image)
        let w = image.extent.width, h = image.extent.height
        let f = overlay.frame
        guard w > 0, h > 0, f.width > 0, f.height > 0 else { return CIImage.empty() }
        let sx = f.width / w, sy = f.height / h
        return image.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                                       tx: f.minX - image.extent.minX * sx,
                                                       ty: canvas.height - f.maxY - image.extent.minY * sy))
    }

    /// A normalized CANVAS rect (top-left origin) in CI pixel space (bottom-left origin).
    static func ciRect(_ r: NormalizedRect, canvas: CGSize) -> CGRect {
        CGRect(x: r.x * canvas.width, y: canvas.height - r.maxY * canvas.height,
               width: r.width * canvas.width, height: r.height * canvas.height)
    }

    /// The same on whole pixels, so that two parts of a split screen meet without a seam.
    static func pixels(_ r: NormalizedRect, canvas: CGSize) -> CGRect {
        let rect = ciRect(r, canvas: canvas)
        let (left, right, low, high) = (rect.minX.rounded(), rect.maxX.rounded(), rect.minY.rounded(), rect.maxY.rounded())
        return CGRect(x: left, y: low, width: right - left, height: high - low)
    }
}
