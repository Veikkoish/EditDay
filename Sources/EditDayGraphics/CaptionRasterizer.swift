import AppKit
import CoreGraphics
import CoreText
import EditDayCore
import Foundation
import Synchronization

/// A tight caption bitmap plus where to place it on the canvas.
public struct CaptionImage: Sendable {
    public let image: CGImage
    /// Placement in canvas coordinates, origin top-left (y measured from the top).
    public let frame: CGRect
}

/// Renders caption text (outline under fill) into tight premultiplied-RGBA images. Results are cached.
public final class CaptionRasterizer: Sendable {
    private struct Key: Hashable, Sendable {
        let text: String
        let style: String
        let placement: LayerPlacement
        let width: Double
        let height: Double
    }

    /// Small LRU keyed by `Key`.
    struct LRU<Key: Hashable & Sendable, Value: Sendable>: Sendable {
        let capacity: Int
        var items: [Key: Value] = [:]
        var order: [Key] = []

        mutating func get(_ key: Key) -> Value? {
            guard let v = items[key] else { return nil }
            if let i = order.firstIndex(of: key) { order.remove(at: i); order.append(key) }
            return v
        }

        mutating func put(_ key: Key, _ value: Value) {
            if items[key] != nil, let i = order.firstIndex(of: key) { order.remove(at: i) }
            if items[key] == nil, items.count >= capacity, let oldest = order.first {
                items[oldest] = nil
                order.removeFirst()
            }
            items[key] = value
            order.append(key)
        }
    }

    /// Tight images are small; canvas images are full-frame (~8 MB at 1080×1920), so only a few are kept.
    /// The compositor walks captions in time order, so a short LRU suffices.
    private let cache = Mutex(LRU<Key, CaptionImage>(capacity: 256))
    private let canvasCache = Mutex(LRU<Key, CGImage>(capacity: 8))

    /// Parts of animated captions (`+Words`). The compositor keeps the ones in use.
    let parts = Mutex(LRU<PartKey, CaptionImage>(capacity: 48))

    public init() {}

    /// Name of the font resolved for a style at a given size (diagnostics).
    public static func resolvedFont(style: CaptionStyle, size: CGFloat) -> CTFont {
        makeFont(style: style, size: size)
    }

    private static func key(_ text: String, _ style: CaptionStyle, _ placement: LayerPlacement, _ canvas: CGSize) -> Key {
        Key(text: text, style: "\(style)", placement: placement, width: canvas.width, height: canvas.height)
    }

    /// Tight caption bitmap, shrunk to fit the placement box and framed by `SafeArea.captionFrame`.
    public func render(text: String, style: CaptionStyle, placement: LayerPlacement, canvas: CGSize) -> CaptionImage {
        let key = Self.key(text, style, placement, canvas)
        if let hit = cache.withLock({ $0.get(key) }) { return hit }
        let result = Self.draw(text: text, style: style, placement: placement, canvas: canvas)
        cache.withLock { $0.put(key, result) }
        return result
    }

    /// Transparent canvas-sized image with the caption drawn at its `frame` (for compositors that draw
    /// full-canvas overlays at the origin). Cached.
    public func canvasImage(text: String, style: CaptionStyle, placement: LayerPlacement, canvas: CGSize) -> CGImage {
        let key = Self.key(text, style, placement, canvas)
        if let hit = canvasCache.withLock({ $0.get(key) }) { return hit }
        let tight = render(text: text, style: style, placement: placement, canvas: canvas)
        let w = Int(canvas.width.rounded()), h = Int(canvas.height.rounded())
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return Self.fallbackImage() }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        let f = tight.frame
        ctx.draw(tight.image, in: CGRect(x: f.minX, y: CGFloat(h) - f.maxY, width: f.width, height: f.height))
        let image = ctx.makeImage() ?? Self.fallbackImage()
        canvasCache.withLock { $0.put(key, image) }
        return image
    }

    // MARK: - Drawing

    private static func draw(text rawText: String, style: CaptionStyle, placement: LayerPlacement,
                             canvas: CGSize) -> CaptionImage {
        let text = shown(rawText, style: style)
        let maxW = max(1, min(style.maxWidth, placement.box.width) * canvas.width)
        var fontSize = max(1, style.size * canvas.height)
        var layout = Layout(text: text, style: style, fontSize: fontSize)
        if layout.imageWidth > maxW {
            // Width scales ~linearly with font size; iterate to absorb rounding.
            for _ in 0..<4 where layout.imageWidth > maxW {
                fontSize = max(1, fontSize * maxW / layout.imageWidth * 0.995)
                layout = Layout(text: text, style: style, fontSize: fontSize)
            }
        }
        let w = max(1, Int(layout.imageWidth.rounded(.up)))
        let h = max(1, Int(layout.imageHeight.rounded(.up)))
        let n = SafeArea.captionFrame(imagePixels: CGSize(width: w, height: h), centerY: style.centerY,
                                      placement: placement, canvas: canvas)
        // The origin is whole pixels already; rounding again removes the normalize/denormalize float error.
        let frame = CGRect(x: (n.x * canvas.width).rounded(), y: (n.y * canvas.height).rounded(),
                           width: CGFloat(w), height: CGFloat(h))

        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info) else {
            return CaptionImage(image: fallbackImage(), frame: frame)
        }
        ctx.setAllowsAntialiasing(true); ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.interpolationQuality = .high

        if style.box {
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6))
            let r = min(CGFloat(h) / 2, fontSize * 0.3)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        }

        ctx.setLineJoin(.round); ctx.setLineCap(.round)
        ctx.setLineWidth(style.outlineWidth * fontSize)
        ctx.setStrokeColor(parseColor(style.outlineColor, fallback: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)))
        ctx.setTextDrawingMode(.stroke)
        for row in layout.rows {
            ctx.textPosition = row.origin
            CTLineDraw(row.line, ctx)
        }
        ctx.setFillColor(parseColor(style.color, fallback: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)))
        ctx.setTextDrawingMode(.fill)
        for row in layout.rows {
            ctx.textPosition = row.origin
            CTLineDraw(row.line, ctx)
        }

        return CaptionImage(image: ctx.makeImage() ?? fallbackImage(), frame: frame)
    }

    private struct Layout {
        /// One line, or the lines of a text with line breaks (from a subtitle file), centered on each other.
        let rows: [(line: CTLine, origin: CGPoint)]
        let imageWidth: CGFloat
        let imageHeight: CGFloat

        init(text: String, style: CaptionStyle, fontSize: CGFloat) {
            let font = CaptionRasterizer.makeFont(style: style, size: fontSize)
            let strings = text.contains(where: \.isNewline) ? text.split(whereSeparator: \.isNewline).map(String.init) : [text]
            var placed: [(line: CTLine, origin: CGPoint)] = [], all = CGRect.null
            for (n, string) in strings.enumerated() {
                let line = CaptionRasterizer.line(string, style: style, font: font)
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                let origin = CGPoint(x: strings.count == 1 ? 0 : -ink.midX, y: -CGFloat(n) * fontSize * 1.2)
                all = all.union(CGRect(x: origin.x + ink.minX, y: origin.y + ink.minY, width: max(1, ink.width), height: max(1, ink.height)))
                placed.append((line, origin))
            }
            let stroke = style.outlineWidth * fontSize
            let boxPad = style.box ? fontSize * 0.3 : 0
            let pad = stroke / 2 + 2 + boxPad
            imageWidth = all.width + 2 * pad
            imageHeight = all.height + 2 * pad
            rows = placed.map { ($0.line, CGPoint(x: $0.origin.x + pad - all.minX, y: $0.origin.y + pad - all.minY)) }
        }
    }

    /// The text in the case the style asks for.
    static func shown(_ text: String, style: CaptionStyle) -> String {
        style.lowercase ? SpeechLanguage(stored: style.language).lowercased(text) : text
    }

    /// Letters a font lacks come from the system's fonts for their script. English text gets no more than its font.
    static func line(_ text: String, style: CaptionStyle, font: CTFont) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let language = SpeechLanguage(stored: style.language)
        if !language.isEnglish {
            // The same Chinese character is drawn differently in Japan, China and Taiwan.
            attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = language.code == "zh" ? "zh-Hans" : language.code
        }
        if TextPieces.hasRightToLeft(text) {
            // A Latin name at the beginning does not turn an Arabic line around.
            let paragraph = NSMutableParagraphStyle()
            paragraph.baseWritingDirection = language.isRightToLeft || TextPieces.startsRightToLeft(text) ? .rightToLeft : .leftToRight
            attributes[.paragraphStyle] = paragraph
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    static func makeFont(style: CaptionStyle, size: CGFloat) -> CTFont {
        let rounded = roundedSystemFont(weight: weight(style.weight), size: size)
        if style.font != "SF Pro Rounded", let custom = CaptionFonts.font(family: style.font, weight: style.weight, size: size) {
            return custom as CTFont
        }
        return rounded as CTFont
    }

    private static func roundedSystemFont(weight: NSFont.Weight, size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let desc = base.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: desc, size: size) {
            return f
        }
        return base
    }

    private static func weight(_ name: String) -> NSFont.Weight {
        switch name.lowercased() {
        case "ultralight": .ultraLight
        case "thin": .thin
        case "light": .light
        case "regular": .regular
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        case "heavy": .heavy
        case "black": .black
        default: .semibold
        }
    }

    /// `#RRGGBB` or `#RRGGBBAA` in sRGB.
    static func parseColor(_ hex: String, fallback: CGColor) -> CGColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return fallback }
        let hasAlpha = s.count == 8
        let r = CGFloat((v >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
        let g = CGFloat((v >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
        let b = CGFloat((v >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
        let a = hasAlpha ? CGFloat(v & 0xFF) / 255 : 1
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    static func fallbackImage() -> CGImage {
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
        // 1x1 RGBA context creation cannot realistically fail; guard keeps this free of force unwraps.
        guard let image = ctx?.makeImage() else { preconditionFailure("CGContext unavailable") }
        return image
    }
}
