import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import EditDayGraphics

/// Recipe for `Tests/EditDayMediaTests/Fixtures/alpha64.mov` (see that folder's README). Writes the file only when
/// `EDITDAY_WRITE_ALPHA64` is set to the output path; otherwise it renders to a temp file and checks the size budget.
@Suite @MainActor struct AlphaFixtureRecipeTests {
    /// 64×64, 30 fps, 20 frames (0.67 s; cutaways shorter than 0.5 s are skipped): left half transparent, right half
    /// opaque white, centered 16×16 50 % red (copied over both halves).
    static func write(to url: URL) async throws {
        let writer = try AlphaVideoWriter(url: url, width: 64, height: 64, fps: 30)
        for n in 0..<20 {
            let buffer = try writer.makeBuffer()
            CVPixelBufferLockBaseAddress(buffer, [])
            let ctx = try #require(CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: 64, height: 64, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: PixelFrames.sRGB,
                bitmapInfo: PixelFrames.bitmapInfo))
            ctx.clear(CGRect(x: 0, y: 0, width: 64, height: 64))
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 32, y: 0, width: 32, height: 64))
            ctx.setBlendMode(.copy)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5))
            ctx.fill(CGRect(x: 24, y: 24, width: 16, height: 16))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try await writer.append(buffer, frame: n)
        }
        try await writer.finish()
    }

    @Test func alpha64Recipe() async throws {
        let env = ProcessInfo.processInfo.environment["EDITDAY_WRITE_ALPHA64"]
        let url = env.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("alpha64-\(UUID().uuidString).mov")
        defer { if env == nil { try? FileManager.default.removeItem(at: url) } }
        try await Self.write(to: url)
        let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        #expect(size < 20_000, "alpha64.mov is \(size) bytes")
        let back = try await AlphaClipReader.readback(url, probe: .none, fps: 30, compareWith: nil)
        #expect(back.containsAlphaChannel && back.frames == 20)
    }
}
