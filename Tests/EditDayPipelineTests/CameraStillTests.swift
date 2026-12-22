import CoreGraphics
import EditDayCore
@testable import EditDayMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditDayPipeline

/// How large a still is decoded for the camera that moves over it.
@Suite struct CameraStillTests {
    static let canvas = CGSize(width: 270, height: 480)

    static func png(_ width: Int, _ height: Int, in dir: URL) throws -> URL {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let url = dir.appendingPathComponent("\(width).png")
        let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(out))
        return url
    }

    @Test func decodeSizeFollowsTheClosestZoom() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-camera-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let large = try Self.png(5400, 9600, in: dir), small = try Self.png(540, 960, in: dir)
        func height(_ url: URL, zoom: Double?, crop: NormalizedRect? = nil) throws -> Int {
            let still = RenderLayerProvider.Still(url: url, placement: .fullFrame, crop: crop, zoom: zoom)
            return try #require(RenderLayerProvider.image(still, canvas: Self.canvas)).image.height
        }
        #expect(try height(large, zoom: nil) == 500)
        #expect(try height(large, zoom: 0.5) == 500)
        #expect(abs(try height(large, zoom: 4) - 1997) <= 1)
        #expect(try height(large, zoom: 20) == 8192)
        #expect(try height(small, zoom: 20) == 960)
        let half = NormalizedRect(x: 0, y: 0, width: 0.5, height: 0.5)
        #expect(abs(try height(large, zoom: 4, crop: half) - 1997) <= 2)
    }

    /// The compositor draws values as they are, so the same colour has to arrive as the same values from any kind of file.
    @Test(arguments: [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998, CGColorSpace.itur_709].map { $0 as String })
    func photosArriveInSRGB(space: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-colour-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // 709 pictures are frames of our own videos, whose values are drawn as they are.
        let asIs = space == CGColorSpace.itur_709 as String
        let own = try #require(CGColorSpace(name: space as CFString)), sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let color = try #require(CGColor(colorSpace: asIs ? own : sRGB, components: [0.88, 0.63, 0.37, 1]))
        let ctx = try #require(CGContext(data: nil, width: 54, height: 96, bitsPerComponent: 8, bytesPerRow: 0, space: own,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: 54, height: 48))
        let url = dir.appendingPathComponent("a.png")
        let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, try #require(ctx.makeImage()), nil)
        try #require(CGImageDestinationFinalize(out))

        let still = RenderLayerProvider.Still(url: url, placement: .fullFrame, crop: nil, zoom: nil)
        let image = try #require(RenderLayerProvider.image(still, canvas: Self.canvas)).image
        let read = try #require(GradeRenderer.pixels(of: image, width: 54)).rgba
        func pixel(_ y: Int) -> [Int] { (0..<4).map { Int(read[(y * 54 + 27) * 4 + $0]) } }
        #expect(pixel(10)[3] == 0, "still transparent")
        for (got, wanted) in zip(pixel(80), [224, 161, 94, 255]) { #expect(abs(got - wanted) <= 2, "\(space): \(pixel(80))") }
    }
}
