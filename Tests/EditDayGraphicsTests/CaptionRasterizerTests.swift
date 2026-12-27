import AppKit
import CoreGraphics
import CoreText
import EditDayCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditDayGraphics

private let canvas = CGSize(width: 1080, height: 1920)

/// RGBA8 premultiplied pixels of an image, row 0 = top.
private func pixels(_ img: CGImage) -> (w: Int, h: Int, data: [UInt8]) {
    let w = img.width, h = img.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    data.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return (w, h, data)
}

@Test func styleLoaderLoadsDefault() throws {
    let (caption, audio) = try StyleLoader.load()
    #expect(caption == CaptionStyle.default)
    #expect(audio == AudioTarget.default)
    #expect(throws: GraphicsError.self) { try StyleLoader.load(name: "nope") }
}

@Test func rendersCenteredTightCaption() throws {
    let r = CaptionRasterizer()
    let style = CaptionStyle.default
    let out = r.render(text: "called Ki", style: style, placement: .fullFrame, canvas: canvas)
    let font = CaptionRasterizer.resolvedFont(style: style, size: 80)
    print("RESOLVED FONT:", CTFontCopyFullName(font), "family:", CTFontCopyFamilyName(font))
    #expect(Double(out.image.width) <= 0.84 * 1080)
    #expect(abs(out.frame.midX - 540) <= 1)
    #expect(abs(out.frame.midY - 0.70 * 1920) <= 2)
    #expect(out.frame.width == CGFloat(out.image.width))

    let p = pixels(out.image)
    var white = 0, dark = 0
    for y in 0..<p.h { for x in 0..<p.w {
        let i = (y * p.w + x) * 4
        let a = p.data[i + 3]
        if a > 250 && p.data[i] > 240 && p.data[i + 1] > 240 && p.data[i + 2] > 240 { white += 1 }
        if a > 250 && p.data[i] < 15 && p.data[i + 1] < 15 && p.data[i + 2] < 15 { dark += 1 }
    } }
    #expect(white > 200)
    #expect(dark > 200)
    // Center band has white; outer border columns have dark outline (not white).
    let cy = p.h / 2
    var centerWhite = 0
    for x in (p.w / 4)..<(3 * p.w / 4) {
        let i = (cy * p.w + x) * 4
        if p.data[i] > 240 && p.data[i + 3] > 240 { centerWhite += 1 }
    }
    #expect(centerWhite > 0)
    // Corner pixel is transparent (tight image, no box).
    #expect(p.data[3] < 10)
}

@Test func longTextShrinksToFit() {
    let r = CaptionRasterizer()
    let out = r.render(text: "extraordinarily long caption text", style: .default, placement: .fullFrame, canvas: canvas)
    #expect(Double(out.image.width) <= 0.84 * 1080)
    #expect(out.image.width > 600)
    #expect(abs(out.frame.midX - 540) <= 1)
}

@Test func cacheReturnsSameImage() {
    let r = CaptionRasterizer()
    let a = r.render(text: "hello", style: .default, placement: .fullFrame, canvas: canvas)
    let b = r.render(text: "hello", style: .default, placement: .fullFrame, canvas: canvas)
    #expect(a.image === b.image)
    let c = r.render(text: "hello", style: .default, placement: .fullFrame, canvas: CGSize(width: 720, height: 1280))
    #expect(a.image !== c.image)
}

@Test func lowercaseOption() {
    let r = CaptionRasterizer()
    var lower = CaptionStyle.default; lower.lowercase = true
    let a = r.render(text: "HELLO", style: lower, placement: .fullFrame, canvas: canvas)
    let b = r.render(text: "hello", style: .default, placement: .fullFrame, canvas: canvas)
    let c = r.render(text: "HELLO", style: .default, placement: .fullFrame, canvas: canvas)
    #expect(a.image.width == b.image.width && a.image.height == b.image.height)
    #expect(c.image.width != b.image.width)
}

@Test func boxAndColors() {
    var s = CaptionStyle.default; s.box = true; s.color = "#FF0000FF"
    let out = CaptionRasterizer().render(text: "box", style: s, placement: .fullFrame, canvas: canvas)
    let p = pixels(out.image)
    let mid = (p.h / 2 * p.w + 4) * 4
    #expect(p.data[mid + 3] > 100) // box region left edge is 60% black
}

@Test func writesSamplePNG() throws {
    let r = CaptionRasterizer()
    let out = r.render(text: "called Ki", style: .default, placement: .fullFrame, canvas: canvas)
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let ctx = try #require(CGContext(data: nil, width: 1080, height: 1920, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
    // frame is top-left origin; CG is bottom-left.
    let f = out.frame
    ctx.draw(out.image, in: CGRect(x: f.minX, y: 1920 - f.maxY, width: f.width, height: f.height))
    let img = try #require(ctx.makeImage())
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("caption-sample.png")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, img, nil)
    #expect(CGImageDestinationFinalize(dest))
}

@Test func canvasImageIsCanvasSizedAndCached() {
    let r = CaptionRasterizer()
    let canvas = CGSize(width: 540, height: 960)
    let a = r.canvasImage(text: "Hello world", style: .default, placement: .fullFrame, canvas: canvas)
    #expect(a.width == 540 && a.height == 960)
    #expect(r.canvasImage(text: "Hello world", style: .default, placement: .fullFrame, canvas: canvas) === a)
    #expect(r.canvasImage(text: "Other", style: .default, placement: .fullFrame, canvas: canvas) !== a)
}

@Test func defaultStyleSizes() throws {
    #expect(CaptionStyle.default.size == 0.040 && CaptionStyle.default.maxChars == 16)
    let loaded = try StyleLoader.load(name: "default").caption
    #expect(loaded.size == 0.040 && loaded.maxChars == 16)
}

@Test func safeBoxPlacementCentersAndShrinks() throws {
    let placement = SafeArea.captionPlacement(style: .default, platforms: try PlatformLoader.loadAll())
    let r = CaptionRasterizer()
    let short = r.render(text: "called Ki", style: .default, placement: placement, canvas: canvas)
    #expect(abs(short.frame.midX - 0.5 * 1080) <= 2)
    for text in ["called Ki", "extraordinarily long caption text"] {
        let f = r.render(text: text, style: .default, placement: placement, canvas: canvas).frame
        #expect(f.minX >= placement.box.x * 1080 - 1 && f.maxX <= placement.box.maxX * 1080 + 1)
        #expect(f.minY >= placement.box.y * 1920 && f.maxY <= placement.box.maxY * 1920)
    }
}

@Test func placementIsPartOfTheCacheKey() throws {
    let placement = LayerPlacement(box: NormalizedRect(x: 0.07, y: 0.135, width: 0.5, height: 0.6), fit: .contain)
    let r = CaptionRasterizer()
    let a = r.render(text: "hello", style: .default, placement: .fullFrame, canvas: canvas)
    let b = r.render(text: "hello", style: .default, placement: placement, canvas: canvas)
    #expect(a.frame != b.frame)
    #expect(r.render(text: "hello", style: .default, placement: placement, canvas: canvas).image === b.image)
}

@Test func presetsDecodeAndDiffer() throws {
    let presets = StyleLoader.presets
    #expect(presets.map(\.name) == ["Clean", "Bold Box", "Outline", "Lowercase Soft", "Big Center",
                                       "Spoken Word", "Word Box", "Word by Word", "Keywords"])
    #expect(presets.map(\.id) == StyleLoader.presetIDs)
    #expect(presets.indices.allSatisfy { i in presets.indices.allSatisfy { $0 == i || presets[$0].style != presets[i].style } })
    for p in presets {
        #expect(p.style.maxWords == CaptionStyle.default.maxWords && p.style.maxChars == CaptionStyle.default.maxChars)
        #expect((try StyleLoader.load(name: p.id)).caption == p.style)
        #expect((0.02...0.10).contains(p.style.size) && (0.1...0.9).contains(p.style.centerY))
    }
    #expect(presets[1].style.box && presets[3].style.lowercase)
}

@Test func swatchDrawsVisibleCaption() throws {
    let preset = try #require(StyleLoader.presets.first)
    let image = CaptionFonts.swatch(style: preset.style, text: "Caption", side: 200)
    #expect(image.width == 200 && image.height == 200)
    #expect(pixels(image).data.enumerated().contains { $0.offset % 4 == 3 && $0.element > 0 })
}

@Test func fontInstalledCheck() {
    #expect(CaptionFonts.isInstalled("SF Pro Rounded"))
    #expect(CaptionFonts.isInstalled("Helvetica Neue"))
    #expect(!CaptionFonts.isInstalled("No Such Font Family"))
    #expect(CaptionFonts.installedFamilies().contains("Helvetica Neue"))
}
