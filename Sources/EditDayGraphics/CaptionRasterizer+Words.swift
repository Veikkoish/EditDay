import CoreGraphics
import CoreText
import EditDayCore
import Foundation
import Synchronization

/// Captions drawn word by word: the word being said, keywords, and parts that come in on their own.
///
/// The layout depends on the text and the style alone, measured with a box behind every word where there can be one, and every part is
/// drawn from the same lines. So nothing moves when another word is said. Without a box it is the layout of a still caption.
extension CaptionRasterizer {
    struct PartKey: Hashable, Sendable {
        let text: String
        let words: [CaptionWord]
        let part: CaptionPart
        let style: String
        let placement: LayerPlacement
        let width: Double
        let height: Double
    }

    /// Lowest contrast (WCAG) of the word on its box before black or white is used instead.
    static let readable = 3.0

    /// Nil for a part that shows nothing. A single word is cut out of the caption, in its own frame.
    public func render(text: String, words: [CaptionWord], part: CaptionPart, style: CaptionStyle, placement: LayerPlacement,
                       canvas: CGSize) -> CaptionImage? {
        guard !part.words.isEmpty || (part.isCard && style.box) else { return nil }
        // Times do not change the picture.
        let untimed = words.map { CaptionWord(pieces: $0.pieces, text: "", start: 0, isKeyword: $0.isKeyword) }
        let key = PartKey(text: text, words: untimed, part: part, style: "\(style)", placement: placement,
                          width: canvas.width, height: canvas.height)
        if let hit = parts.withLock({ $0.get(key) }) { return hit }
        let layout = WordLayout.fitting(text: text, words: words, style: style, placement: placement, canvas: canvas)
        let image = Self.draw(layout, words: words, part: part, style: style, placement: placement, canvas: canvas)
        parts.withLock { $0.put(key, image) }
        return image
    }

    /// Where the whole caption goes on the canvas, whatever is being said.
    public static func frame(text: String, words: [CaptionWord], style: CaptionStyle, placement: LayerPlacement, canvas: CGSize) -> CGRect {
        WordLayout.fitting(text: text, words: words, style: style, placement: placement, canvas: canvas)
            .frame(style: style, placement: placement, canvas: canvas)
    }

    private static func draw(_ layout: WordLayout, words: [CaptionWord], part: CaptionPart, style: CaptionStyle, placement: LayerPlacement,
                             canvas: CGSize) -> CaptionImage {
        let full = layout.frame(style: style, placement: placement, canvas: canvas)
        /// What is drawn of it, bottom-left origin.
        var piece = CGRect(origin: .zero, size: full.size)
        if !part.isCard {
            let shown = part.words.compactMap { layout.boxes[$0] }.reduce(CGRect.null) { $0.union($1) }
            // Accents reach above the box.
            piece = shown.insetBy(dx: -layout.pad, dy: -layout.pad - layout.fontSize * 0.3).integral.intersection(piece)
        }
        let frame = CGRect(x: full.minX + piece.minX, y: full.maxY - piece.maxY, width: max(1, piece.width), height: max(1, piece.height))
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info) else { return CaptionImage(image: fallbackImage(), frame: frame) }
        ctx.setAllowsAntialiasing(true); ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.interpolationQuality = .high
        ctx.translateBy(x: -piece.minX, y: -piece.minY)

        func rounded(_ rect: CGRect, _ radius: CGFloat, _ color: CGColor) {
            let r = min(rect.width / 2, rect.height / 2, radius)
            ctx.setFillColor(color)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        }
        if style.box, part.isCard {
            rounded(CGRect(origin: .zero, size: full.size), layout.fontSize * 0.3, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6))
        }

        let boxed = style.highlight == .box ? part.spoken : nil
        ctx.setLineJoin(.round); ctx.setLineCap(.round)
        ctx.setLineWidth(style.outlineWidth * layout.fontSize)
        ctx.setStrokeColor(parseColor(style.outlineColor, fallback: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)))
        ctx.setTextDrawingMode(.stroke)
        // The box is the word's outline.
        layout.draw(ctx) { part.words.contains($0) && $0 != boxed }
        if let boxed, let box = layout.boxes[boxed] {
            rounded(box, layout.fontSize * 0.2, parseColor(style.highlightFill, fallback: CGColor(srgbRed: 1, green: 0.9, blue: 0, alpha: 1)))
        }
        ctx.setTextDrawingMode(.fill)
        for (color, those) in Dictionary(grouping: part.words, by: { color(of: $0, words: words, part: part, style: style) }).sorted(by: { $0.key < $1.key }) {
            ctx.setFillColor(parseColor(color, fallback: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)))
            layout.draw(ctx) { those.contains($0) }
        }
        return CaptionImage(image: ctx.makeImage() ?? fallbackImage(), frame: frame)
    }

    /// The word being said wins over a keyword, so that the highlight never skips one.
    static func color(of word: Int, words: [CaptionWord], part: CaptionPart, style: CaptionStyle) -> String {
        if word == part.spoken {
            guard style.highlight == .box else { return style.highlightFill }
            return readableColor(style.color, on: style.highlightFill)
        }
        return words.indices.contains(word) && words[word].isKeyword ? style.keywordFill : style.color
    }

    /// `color` if it can be read on `box`, else black or white.
    static func readableColor(_ color: String, on box: String) -> String {
        if contrast(color, box) >= readable { return color }
        return contrast("#000000", box) >= contrast("#FFFFFF", box) ? "#000000" : "#FFFFFF"
    }

    static func contrast(_ a: String, _ b: String) -> Double {
        func light(_ hex: String) -> Double {
            let parts = (parseColor(hex, fallback: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)).components ?? [1, 1, 1]).prefix(3)
                .map { Double($0) <= 0.04045 ? Double($0) / 12.92 : pow((Double($0) + 0.055) / 1.055, 2.4) }
            return parts.count == 3 ? 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2] : 1
        }
        let (x, y) = (light(a), light(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

/// Lines of a caption and the place of each word, bottom-left origin.
private struct WordLayout {
    struct Line {
        let line: CTLine
        var origin: CGPoint
        /// Character ranges of the words on it.
        let words: [(word: Int, range: Range<Int>)]
    }

    let fontSize: CGFloat
    private(set) var lines: [Line] = []
    /// The box of each word, whether it is drawn or not.
    private(set) var boxes: [Int: CGRect] = [:]
    private(set) var size: CGSize = .zero
    /// Around the letters: outline, a little air, and the card's own box.
    let pad: CGFloat

    /// The size in the style, or as much smaller as the caption needs to fit.
    static func fitting(text: String, words: [CaptionWord], style: CaptionStyle, placement: LayerPlacement, canvas: CGSize) -> WordLayout {
        let widest = max(1, min(style.maxWidth, placement.box.width) * canvas.width)
        var fontSize = max(1, style.size * canvas.height)
        var layout = WordLayout(text: text, words: words, style: style, fontSize: fontSize)
        for _ in 0..<4 where layout.size.width > widest {
            fontSize = max(1, fontSize * widest / layout.size.width * 0.995)
            layout = WordLayout(text: text, words: words, style: style, fontSize: fontSize)
        }
        return layout
    }

    init(text rawText: String, words: [CaptionWord], style: CaptionStyle, fontSize: CGFloat) {
        self.fontSize = fontSize
        let font = CaptionRasterizer.makeFont(style: style, size: fontSize)
        pad = style.outlineWidth * fontSize / 2 + 2 + (style.box ? fontSize * 0.3 : 0)
        let hasBoxes = style.highlight == .box
        // As high for every word, with or without tall letters, and less wide than half a space on each side.
        let below = CTFontGetDescent(font) * 0.95, above = CTFontGetCapHeight(font) + fontSize * 0.16, side = fontSize * 0.135
        let spacing = max(fontSize * 1.2, below + above + fontSize * 0.08)
        var wordOf: [Int: Int] = [:]
        for (i, word) in words.enumerated() { for piece in word.pieces { wordOf[piece] = i } }
        var piece = 0, all = CGRect.null
        for (row, string) in CaptionRasterizer.shown(rawText, style: style).split(whereSeparator: \.isNewline).map(String.init).enumerated() {
            let line = CaptionRasterizer.line(string, style: style, font: font)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            var ranges: [Int: Range<Int>] = [:]
            for part in TextPieces.ranges(string) {
                let from = string.utf16.distance(from: string.startIndex, to: part.lowerBound)
                let range = from..<string.utf16.distance(from: string.startIndex, to: part.upperBound)
                if let word = wordOf[piece] { ranges[word] = ranges[word].map { $0.lowerBound..<range.upperBound } ?? range }
                piece += 1
            }
            // Rows are centered on each other; the first one stays where a single line is.
            let origin = CGPoint(x: -ink.midX, y: -CGFloat(row) * spacing)
            // Thai marks and Chinese characters stand higher than a Latin capital, and Arabic hangs lower. Without spaces there is no air beside a word.
            let unspaced = TextPieces.hasUnspaced(string), mirrored = TextPieces.hasRightToLeft(string)
            let top = unspaced || mirrored ? max(above, ink.maxY + fontSize * 0.08) : above, bottom = unspaced || mirrored ? max(below, fontSize * 0.08 - ink.minY) : below
            let air = unspaced ? fontSize * 0.03 : side
            for (word, range) in ranges {
                let a = CTLineGetOffsetForStringIndex(line, range.lowerBound, nil), b = CTLineGetOffsetForStringIndex(line, range.upperBound, nil)
                let span = mirrored ? Self.span(of: range, in: line) ?? (min(a, b), max(a, b)) : (min(a, b), max(a, b))
                boxes[word] = CGRect(x: origin.x + span.0 - air, y: origin.y - bottom, width: span.1 - span.0 + 2 * air, height: bottom + top)
            }
            // An empty line, or one of spaces, has no ink.
            all = all.union(CGRect(x: origin.x + ink.minX, y: origin.y + ink.minY, width: max(1, ink.width), height: max(1, ink.height)).insetBy(dx: -pad, dy: -pad))
            lines.append(Line(line: line, origin: origin, words: ranges.map { ($0.key, $0.value) }))
        }
        if hasBoxes { for box in boxes.values { all = all.union(box.insetBy(dx: -2, dy: -2)) } }
        guard !all.isNull else { return }
        size = all.size
        for i in lines.indices { lines[i].origin.x -= all.minX; lines[i].origin.y -= all.minY }
        for word in boxes.keys { boxes[word] = boxes[word]?.offsetBy(dx: -all.minX, dy: -all.minY) }
    }

    /// From where to where the letters of a word go. Where both directions meet, the place before a letter is not beside the one after it.
    private static func span(of range: Range<Int>, in line: CTLine) -> (CGFloat, CGFloat)? {
        var from = CGFloat.infinity, to = -CGFloat.infinity
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: 0)
            var characters = [CFIndex](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetStringIndices(run, all, &characters); CTRunGetPositions(run, all, &places); CTRunGetAdvances(run, all, &advances)
            for i in 0..<count where range.contains(characters[i]) {
                from = min(from, places[i].x); to = max(to, places[i].x + advances[i].width)
            }
        }
        return from < to ? (from, to) : nil
    }

    func frame(style: CaptionStyle, placement: LayerPlacement, canvas: CGSize) -> CGRect {
        let w = max(1, Int(size.width.rounded(.up))), h = max(1, Int(size.height.rounded(.up)))
        let n = SafeArea.captionFrame(imagePixels: CGSize(width: w, height: h), centerY: style.centerY, placement: placement, canvas: canvas)
        return CGRect(x: (n.x * canvas.width).rounded(), y: (n.y * canvas.height).rounded(), width: CGFloat(w), height: CGFloat(h))
    }

    /// Draws the letters of the words that `include` takes, at the places they have in the whole line.
    func draw(_ ctx: CGContext, _ include: (Int) -> Bool) {
        for line in lines {
            let shown = line.words.filter { include($0.word) }
            guard !shown.isEmpty else { continue }
            let whole = shown.count == line.words.count
            for run in CTLineGetGlyphRuns(line.line) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                ctx.textPosition = line.origin
                if whole { CTRunDraw(run, ctx, CFRange(location: 0, length: 0)); continue }
                var characters = [CFIndex](repeating: 0, count: count)
                CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &characters)
                var i = 0
                while i < count {
                    guard shown.contains(where: { $0.range.contains(characters[i]) }) else { i += 1; continue }
                    var end = i + 1
                    while end < count, shown.contains(where: { $0.range.contains(characters[end]) }) { end += 1 }
                    ctx.textPosition = line.origin
                    CTRunDraw(run, ctx, CFRange(location: i, length: end - i))
                    i = end
                }
            }
        }
    }
}
