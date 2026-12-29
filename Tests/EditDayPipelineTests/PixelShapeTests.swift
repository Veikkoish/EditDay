import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// Some cameras store wide pixels (1440×1080 shown as 1920×1080). A round thing must stay round everywhere.
@Suite(.heavyMedia) struct PixelShapeTests {
    @Test(.enabled(if: hasFFmpeg), arguments: [(1440, "4/3"), (1920, "1/1"), (2160, "8/9")])
    func circlesStayRound(width: Int, pixel: String) async throws {
        let f = try SessionFixture()
        defer { withExtendedLifetime(f) {} }
        let media = f.dir.appendingPathComponent("media/a.mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        p.arguments = ["-y", "-v", "error", "-f", "lavfi", "-i", "color=black:s=1920x1080:r=30:d=2", "-f", "lavfi", "-i", "sine=440:d=2",
                       "-vf", "format=gray,geq=lum='if(lt(hypot(X-960,Y-540),250),255,0)',scale=\(width):1080,setsar=\(pixel)",
                       "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", media.path]
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        try f.store.mutate(command: "test") { p in
            p.sources = [Source(id: "a", mediaId: "sha256:x", path: "media/a.mov", role: .talent, duration: 2)]
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2)]
            return "setup"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let content = await session.content
        let plain = try Self.circle(try await StillFrame.image(content: content, atOutput: 1))
        #expect(abs(plain.width - 444) <= 4 && abs(plain.height - 444) <= 4, "still: \(plain)")

        let proxies = PreviewProxies(projectDir: f.dir)
        _ = try await proxies.generate(try #require(content.inputs.project.sources.first), original: media)
        var proxied = content
        proxied.inputs.sources = proxies.sources(for: content.inputs)
        try #require(proxied.inputs.sources["a"] != content.inputs.sources["a"])
        let small = try Self.circle(try await StillFrame.image(content: proxied, atOutput: 1))
        #expect(abs(small.width - 444) <= 6 && abs(small.height - 444) <= 6, "proxy: \(small)")

        try await session.reverseClips([.picture("c1")])
        let turned = try Self.circle(try await StillFrame.image(content: await session.content, atOutput: 1))
        #expect(abs(turned.width - 444) <= 4 && abs(turned.height - 444) <= 4, "reversed: \(turned)")
    }

    /// Size of the bright area along the middle row and column (twice its upper half: captions cover the lower one).
    static func circle(_ image: CGImage) throws -> CGSize {
        let w = image.width, h = image.height
        var out = [UInt8](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return CGSize(width: (0..<w).filter { out[(h / 2 * w + $0) * 4] > 127 }.count, height: 2 * (0..<h / 2).filter { out[($0 * w + w / 2) * 4] > 127 }.count)
    }
}
