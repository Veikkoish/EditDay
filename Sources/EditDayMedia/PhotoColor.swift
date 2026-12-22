import CoreGraphics

/// The compositor draws pixel values as they are, so a photo has to be in sRGB before it gets there. Phones save Display P3.
public enum PhotoColor {
    private static let plain: Set<String> = [CGColorSpace.sRGB as String, CGColorSpace.itur_709 as String, "kCGColorSpaceCoreMedia709",
                                             "kCGColorSpaceDeviceRGB"]

    /// `image` converted to sRGB, or itself when it already is, says nothing, or cannot be drawn.
    public static func sRGB(_ image: CGImage) -> CGImage {
        guard let space = image.colorSpace, space.model == .rgb, space.name.map({ !plain.contains($0 as String) }) ?? true,
              let target = CGColorSpace(name: CGColorSpace.sRGB) else { return image }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: target, bitmapInfo: alpha.rawValue) else { return image }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }
}
