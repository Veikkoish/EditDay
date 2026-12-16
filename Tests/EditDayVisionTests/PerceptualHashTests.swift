import CoreGraphics
import Foundation
import Testing
@testable import EditDayVision

private func image(width: Int = 180, height: Int = 160, _ gray: (Int) -> CGFloat) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    for x in 0..<width {
        ctx.setFillColor(gray: gray(x), alpha: 1)
        ctx.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    return ctx.makeImage()!
}

@Test func dHashSeparatesOppositeGradients() {
    let falling = PerceptualHash.dHash(image { 1 - CGFloat($0) / 180 })
    let rising = PerceptualHash.dHash(image { CGFloat($0) / 180 })
    #expect(falling.nonzeroBitCount >= 56)
    #expect(rising == 0)
    #expect(PerceptualHash.hamming(falling, rising) >= 56)
}

@Test func dHashSurvivesRescaling() {
    let f: (Int) -> CGFloat = { ($0 / 40) % 2 == 0 ? 0.9 : 0.1 }
    let a = PerceptualHash.dHash(image(f)), b = PerceptualHash.dHash(image(width: 360, height: 320) { f($0 / 2) })
    #expect(PerceptualHash.hamming(a, b) <= 10)
}

@Test func hashHexRoundTrips() {
    for h: UInt64 in [0, 1, 0xdead_beef, .max] {
        #expect(PerceptualHash.hex(h).count == 16)
        #expect(PerceptualHash.parse(PerceptualHash.hex(h)) == h)
    }
}

@Test func cropKeepsAspectAndAnchor() throws {
    let wide = image(width: 320, height: 160) { _ in 0.5 }
    let crop = try #require(PerceptualHash.crop(wide, aspect: 9.0 / 16, anchor: 1))
    #expect(crop.width == 90 && crop.height == 160)
}

@Test func frameTextTokens() {
    #expect(FrameText.tokens("Blender: Ünit a G4, blender!") == ["blender", "unit", "g4"])
}

@Test func facePresenceMerge() {
    let r = FacePresence.merge(times: [0.1, 0.3, 0.5, 1.5], dt: 0.2, duration: 2)
    #expect(r.count == 2)
    #expect(abs(r[0].upperBound - 0.6) < 1e-9 && abs(r[1].lowerBound - 1.4) < 1e-9)
}

@Test func facePresenceThrowsOnMissingFile() async throws {
    let missing = URL(fileURLWithPath: "/nonexistent/clip.mp4")
    await #expect(throws: VisionError.self) { try await FacePresence.ranges(url: missing) }
}
