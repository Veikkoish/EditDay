import CoreGraphics
import CoreText
import EditDayCore
import Foundation
import ImageIO

/// A clip's picture with a grid of picture fractions over it, so an agent can say where something is.
enum LookPicture {
    static let longSide = 1100.0

    /// `region`: the part of `picture` to show, in its fractions. Labels are always fractions of the whole picture.
    static func draw(_ picture: CGImage, region: NormalizedRect) throws(PipelineError) -> CGImage {
        let w = Double(picture.width), h = Double(picture.height)
        let rect = CGRect(x: region.x * w, y: region.y * h, width: region.width * w, height: region.height * h).integral
        guard let part = picture.cropping(to: rect), part.width > 1, part.height > 1 else { throw .user("Nothing to show there.") }
        // What really was cut out, in fractions.
        let x0 = max(0, rect.minX) / w, y0 = max(0, rect.minY) / h, spanX = Double(part.width) / w, spanY = Double(part.height) / h
        let scale = longSide / Double(max(part.width, part.height)), margin = 34.0
        let size = CGSize(width: Double(part.width) * scale, height: Double(part.height) * scale)
        guard let context = CGContext(data: nil, width: Int(size.width + margin), height: Int(size.height + margin), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw .user("Cannot draw the picture.") }
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.interpolationQuality = .high
        // Labels run along the top and the left.
        context.draw(part, in: CGRect(origin: CGPoint(x: margin, y: 0), size: size))
        let font = CTFontCreateUIFontForLanguage(.system, 12, nil)
        func label(_ text: String, _ x: Double, _ y: Double) {
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font as Any,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ])), context)
        }
        for (across, from, span, length) in [(true, x0, spanX, size.width), (false, y0, spanY, size.height)] {
            let step = step(span), digits = step < 0.05 - 1e-9 ? 2 : step < 0.1 - 1e-9 ? 2 : 1
            var n = Int((from / step).rounded(.up))
            while Double(n) * step <= from + span + 1e-9 {
                let value = Double(n) * step, at = (value - from) / span * length
                // Dark and light side by side show on any picture.
                for (gray, shift) in [(0.0, 1.0), (1.0, 0.0)] {
                    context.setStrokeColor(gray: gray, alpha: 0.4)
                    context.setLineWidth(1)
                    if across {
                        context.strokeLineSegments(between: [CGPoint(x: margin + at + shift, y: 0), CGPoint(x: margin + at + shift, y: size.height)])
                    } else {
                        context.strokeLineSegments(between: [CGPoint(x: margin, y: size.height - at - shift), CGPoint(x: margin + size.width, y: size.height - at - shift)])
                    }
                }
                let text = Format.number(value, digits)
                if across { label(text, min(margin + at - 10, margin + size.width - 24), size.height + 10) } else {
                    label(text, 4, min(max(2, size.height - at - 4), size.height - 10))
                }
                n += 1
            }
        }
        guard let image = context.makeImage() else { throw .user("Cannot draw the picture.") }
        return image
    }

    /// Five to twelve lines across.
    private static func step(_ span: Double) -> Double { [0.01, 0.02, 0.05, 0.1].first { span / $0 <= 12 } ?? 0.1 }

    static func write(_ image: CGImage, to url: URL) throws(PipelineError) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { throw .user("Cannot write \(url.path)") }
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { throw .user("Cannot write \(url.path)") }
    }
}
