import CoreGraphics
import CoreText
import EditDayCore
import Foundation
import ImageIO

/// Labelled tiles in one small PNG, so an agent can judge colours from a single picture.
enum GradeSheet {
    struct Tile {
        let label: String
        /// Drawn side by side.
        let images: [CGImage]
    }

    static let maxPairs = 8

    static func write(_ tiles: [Tile], to url: URL, width: Double = 150) throws(PipelineError) {
        guard let first = tiles.first?.images.first else { throw .user("No frame to show.") }
        let cell = CGSize(width: width, height: width * Double(first.height) / Double(first.width)), gap = 8.0, label = 18.0
        let across = tiles.map(\.images.count).max() ?? 1
        let perRow = min(tiles.count, max(1, across == 1 ? 5 : 4)), rows = (tiles.count + perRow - 1) / perRow
        let tileWidth = cell.width * Double(across) + gap, tileHeight = cell.height + label + gap
        let size = CGSize(width: tileWidth * Double(perRow) + gap, height: tileHeight * Double(rows) + gap)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw .user("Cannot draw the sheet.") }
        context.setFillColor(gray: 0.12, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let font = CTFontCreateUIFontForLanguage(.system, 12, nil)
        for (i, tile) in tiles.enumerated() {
            let x = gap + tileWidth * Double(i % perRow), top = size.height - gap - tileHeight * Double(i / perRow)
            for (n, image) in tile.images.enumerated() {
                context.draw(image, in: CGRect(x: x + cell.width * Double(n), y: top - cell.height, width: cell.width, height: cell.height))
            }
            let text = NSAttributedString(string: tile.label, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font as Any,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.9, alpha: 1),
            ])
            context.textPosition = CGPoint(x: x, y: top - cell.height - 14)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let image = context.makeImage(), let out = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw .user("Cannot write the sheet.")
        }
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { throw .user("Cannot write the sheet.") }
    }
}
