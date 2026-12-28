import AVFoundation
import CoreImage
import EditDayCore
import Foundation

extension EditDayCompositor {
    /// Matte values at or below `matteLow` count as 0, at or above `matteHigh` as 1 (video-range YUV round trips move
    /// a flat 0/255 matte by a few codes). Fixed, so every consumer gets the same mask.
    static let matteLow: CGFloat = 4.0 / 255, matteHigh: CGFloat = 251.0 / 255

    /// Layout C: background, then the A frame (`person`, already filled to the canvas) masked by its matte, which goes
    /// through the identical `fill` so both line up pixel for pixel. Nil when the matte frame is unavailable: the
    /// caller then draws plain A (today's output). `placed` moves or fades the picture over a background that stays where it is:
    /// the person alone when `apart`, else person and background as one.
    func cutoutImage(_ cutout: CutoutLayer, person: CIImage, request: AVAsynchronousVideoCompositionRequest,
                     renderID: UUID, canvas: CGSize, zoom: Double = 1, steady: AffineMap? = nil,
                     view: CameraView? = nil, fits: Bool = false, apart: Bool = false, placed: ((CIImage) -> CIImage)? = nil) -> CIImage? {
        guard let buffer = request.sourceReadOnlyPixelBuffer(byTrackID: cutout.matte.trackID) else { return nil }
        let bounds = CGRect(origin: .zero, size: canvas)
        let frame = buffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
        let mask = Self.clampMatte(Self.fill(frame, transform: cutout.matte.preferredTransform,
                                             naturalSize: cutout.matte.naturalSize, canvas: canvas, steady: steady, view: view, fits: fits))
        var background = CIImage(color: .black).cropped(to: bounds)
        if let bg = cutout.background, let layer = backgroundImage(bg, request: request, renderID: renderID, canvas: canvas) {
            background = layer.composited(over: background)
        }
        let subject = Self.zoom(person, scale: zoom, canvas: canvas).applyingFilter("CIBlendWithRedMask", parameters: [
            kCIInputBackgroundImageKey: apart ? CIImage(color: .clear).cropped(to: bounds) : background,
            kCIInputMaskImageKey: Self.zoom(mask, scale: zoom, canvas: canvas),
        ]).cropped(to: bounds)
        return placed.map { $0(subject).composited(over: background) } ?? subject
    }

    /// The background on the full canvas: the provider's still, or the video frame cover-fit after its crop.
    private func backgroundImage(_ background: CutoutLayer.Background, request: AVAsynchronousVideoCompositionRequest,
                                 renderID: UUID, canvas: CGSize) -> CIImage? {
        switch background {
        case .still:
            return cachedLayer(.background, renderID: renderID, canvas: canvas) { $0.background(canvas: canvas) }
        case .video(let trackID, let transform, let naturalSize, let alpha, let crop):
            guard var frame = picture(trackID, request) else { return nil }
            if alpha == .straight { frame = frame.premultiplyingAlpha() }
            return Self.fill(frame, transform: transform, naturalSize: naturalSize,
                             into: CGRect(origin: .zero, size: canvas), crop: crop)
        }
    }

    /// Red channel stretched from [matteLow, matteHigh] to [0, 1] and clamped.
    static func clampMatte(_ matte: CIImage) -> CIImage {
        let scale = 1 / (matteHigh - matteLow)
        let r = CIVector(x: scale, y: 0, z: 0, w: 0)
        return matte.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": r, "inputGVector": r, "inputBVector": r, "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: -matteLow * scale, y: -matteLow * scale, z: -matteLow * scale, w: 1),
        ]).applyingFilter("CIColorClamp")
    }
}
