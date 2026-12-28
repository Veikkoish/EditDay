import AVFoundation
import CoreImage
import EditDayCore

extension EditDayCompositor {
    static func sectionBackground(_ section: CompositionSection, bounds: CGRect) -> CIImage {
        let rgb = UInt32(section.colorHex.dropFirst(), radix: 16) ?? 0
        let color = CIColor(red: CGFloat(rgb >> 16 & 255) / 255,
                            green: CGFloat(rgb >> 8 & 255) / 255,
                            blue: CGFloat(rgb & 255) / 255)
        return CIImage(color: color).cropped(to: bounds)
    }

    /// Mask in canvas coordinates first. Transform the resulting premultiplied image
    /// once, so the edges stay registered even at fractional scales. The clip's own place is inside the layout's frame.
    func sectionSubject(_ section: CompositionSection, person: CIImage, cutout: CutoutLayer?,
                        request: AVAsynchronousVideoCompositionRequest, canvas: CGSize, zoom: Double = 1,
                        steady: AffineMap? = nil, view: CameraView? = nil, fits: Bool = false, marks: (CIImage) -> CIImage = { $0 },
                        placed: (CIImage) -> CIImage = { $0 }) -> CIImage? {
        let bounds = CGRect(origin: .zero, size: canvas)
        var subject = person
        if section.mode == .cutout {
            // While Vision prepares a matte, show the selected backdrop and graphics.
            guard let matte = cutout?.matte,
                  let buffer = request.sourceReadOnlyPixelBuffer(byTrackID: matte.trackID) else { return nil }
            let frame = buffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
            let mask = Self.clampMatte(Self.fill(frame, transform: matte.preferredTransform,
                                                 naturalSize: matte.naturalSize, canvas: canvas, steady: steady, view: view, fits: fits))
            subject = Self.zoom(person, scale: zoom, canvas: canvas).applyingFilter("CIBlendWithRedMask", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: bounds),
                kCIInputMaskImageKey: Self.zoom(mask, scale: zoom, canvas: canvas),
            ])
            // Only on the person: the backdrop is not part of this picture.
            subject = marks(subject).applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: subject])
        } else {
            subject = marks(Self.zoom(person, scale: zoom, canvas: canvas))
        }
        subject = placed(subject)
        let scale = section.scale
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                          tx: (section.centerX - scale / 2) * canvas.width,
                                          ty: (1 - section.centerY - scale / 2) * canvas.height)
        return subject.cropped(to: bounds).transformed(by: transform).cropped(to: bounds)
    }
}
