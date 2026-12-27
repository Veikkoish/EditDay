import CoreGraphics
import EditDayCore
import Foundation

/// A few made-up words in a caption style, for tiles and previews of the look. Drawn as in a video, by the same parts.
public enum CaptionSample {
    /// Seconds after which the sample starts over.
    public static let length = 2.4
    /// Moment that shows what a style does: the second of three words is being said.
    public static let telling = 0.9
    private static let rasterizer = CaptionRasterizer()

    /// `text` in `style` at `time` on a transparent canvas of `size` pixels; the word at `keyword` is a keyword.
    public static func image(style: CaptionStyle, text: String = "Say it clearly", keyword: Int? = 2, at time: Double = telling, size: CGSize) -> CGImage {
        let caption = RenderTimeline.Caption(text: text, start: 0, end: length)
        var words = CaptionWords.timed(caption)
        // Evenly: the sample has no voice to follow.
        for i in words.indices { words[i].start = length * Double(i) / Double(words.count + 1); words[i].isKeyword = i == keyword }
        var s = style
        s.centerY = 0.5
        // Far smaller than a phone: scale the look up, keep the proportions.
        s.size = min(0.5, style.size * 10)
        s.maxWidth = 0.94
        let placement = LayerPlacement(box: NormalizedRect(x: 0, y: 0, width: 1, height: 1), fit: .contain)
        let parts = CaptionMoment.parts(words, start: 0, look: CaptionLook(style), at: time)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: max(1, Int(size.width)), height: max(1, Int(size.height)), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CaptionRasterizer.fallbackImage() }
        ctx.interpolationQuality = .high
        for (part, scale) in parts {
            guard let drawn = rasterizer.render(text: text, words: words, part: part, style: s, placement: placement, canvas: size) else { continue }
            let f = drawn.frame.insetBy(dx: drawn.frame.width * (1 - scale) / 2, dy: drawn.frame.height * (1 - scale) / 2)
            ctx.draw(drawn.image, in: CGRect(x: f.minX, y: size.height - f.maxY, width: f.width, height: f.height))
        }
        return ctx.makeImage() ?? CaptionRasterizer.fallbackImage()
    }
}
