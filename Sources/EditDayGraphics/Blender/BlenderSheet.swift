import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One labelled picture of several stills, so options can be compared at a glance.
public enum BlenderSheet {
    public static func write(_ images: [(file: URL, label: String)], columns: Int? = nil, to url: URL) throws(BlenderError) {
        let pictures = images.compactMap { item -> (CGImage, String)? in
            guard let source = CGImageSourceCreateWithURL(item.file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return (image, item.label)
        }
        guard let first = pictures.first?.0, pictures.count == images.count else { throw .frames("a still is missing") }
        let columns = max(1, columns ?? (pictures.count <= 4 ? pictures.count : Int((Double(pictures.count) / 2).rounded(.up))))
        let rows = (pictures.count + columns - 1) / columns
        let gap = 16, title = 40, w = first.width, h = first.height
        let width = columns * (w + gap) + gap, height = rows * (h + title + gap) + gap
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: PixelFrames.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw .encode("no memory for the sheet") }
        ctx.setFillColor(CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (n, (image, label)) in pictures.enumerated() {
            let x = gap + (n % columns) * (w + gap), top = gap + (n / columns) * (h + title + gap)
            let frame = CGRect(x: x, y: height - top - title - h, width: w, height: h)
            // Transparent stills sit on a mid gray, where both light and dark edges show.
            ctx.setFillColor(CGColor(srgbRed: 0.45, green: 0.45, blue: 0.45, alpha: 1))
            ctx.fill(frame)
            ctx.draw(image, in: frame)
            let text = NSAttributedString(string: label, attributes: [
                .font: NSFont.systemFont(ofSize: 22, weight: .medium), .foregroundColor: NSColor.white,
            ])
            ctx.textPosition = CGPoint(x: CGFloat(x), y: frame.maxY + 12)
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        }
        guard let sheet = ctx.makeImage(),
              let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw .encode("cannot write the sheet") }
        CGImageDestinationAddImage(out, sheet, nil)
        guard CGImageDestinationFinalize(out) else { throw .encode("cannot write \(url.path)") }
    }
}
