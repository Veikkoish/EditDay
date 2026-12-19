import CoreImage
import EditDayCore
import Foundation

extension EditDayCompositor {
    /// Applies basic tweaks to an opaque frame: temperature/tint, exposure, contrast + saturation,
    /// then shadows/highlights. Order is stable so preview and export match. The extent is preserved.
    static func apply(_ raw: ColorAdjust, to image: CIImage) -> CIImage {
        let a = raw.clamped
        guard !a.isIdentity else { return image }
        let extent = image.extent
        var out = image
        if a.temperature != 0 || a.tint != 0 {
            // Neutral = 6500 K; positive temperature warms by moving the target neutral cooler.
            let filter = CIFilter(name: "CITemperatureAndTint")
            filter?.setValue(out, forKey: kCIInputImageKey)
            filter?.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
            filter?.setValue(CIVector(x: 6500 - a.temperature * 2500, y: a.tint * 100), forKey: "inputTargetNeutral")
            out = filter?.outputImage ?? out
        }
        if a.exposure != 0 {
            let filter = CIFilter(name: "CIExposureAdjust")
            filter?.setValue(out, forKey: kCIInputImageKey)
            filter?.setValue(a.exposure, forKey: kCIInputEVKey)
            out = filter?.outputImage ?? out
        }
        if a.contrast != 0 || a.saturation != 0 {
            let filter = CIFilter(name: "CIColorControls")
            filter?.setValue(out, forKey: kCIInputImageKey)
            filter?.setValue(1 + a.contrast * 0.5, forKey: kCIInputContrastKey)
            filter?.setValue(1 + a.saturation, forKey: kCIInputSaturationKey)
            out = filter?.outputImage ?? out
        }
        if a.highlights != 0 || a.shadows != 0 {
            let filter = CIFilter(name: "CIHighlightShadowAdjust")
            filter?.setValue(out, forKey: kCIInputImageKey)
            filter?.setValue(1 + min(0, a.highlights), forKey: "inputHighlightAmount")  // negative recovers highlights
            filter?.setValue(a.shadows, forKey: "inputShadowAmount")
            out = filter?.outputImage ?? out
        }
        return out.cropped(to: extent)
    }
}
