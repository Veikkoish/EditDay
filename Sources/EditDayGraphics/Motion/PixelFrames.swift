import CoreGraphics
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Read-only view of a locked 32BGRA buffer (premultiplied or straight, as the producer made it). Top-left origin.
struct PixelView {
    let base: UnsafeRawPointer
    let bytesPerRow: Int
    let width: Int
    let height: Int

    /// (r, g, b, a) at (x, y).
    func rgba(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let p = base.advanced(by: y * bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
        return (Int(p[2]), Int(p[1]), Int(p[0]), Int(p[3]))
    }

    /// Mean (r, g, b, a) over a rect clipped to the frame.
    func mean(x: Int, y: Int, w: Int, h: Int) -> [Double] {
        var sum = [0.0, 0, 0, 0], n = 0.0
        for yy in max(0, y)..<min(height, y + h) {
            for xx in max(0, x)..<min(width, x + w) {
                let p = rgba(xx, yy)
                sum[0] += Double(p.r); sum[1] += Double(p.g); sum[2] += Double(p.b); sum[3] += Double(p.a); n += 1
            }
        }
        return n > 0 ? sum.map { ($0 / n * 10).rounded() / 10 } : sum
    }
}

enum PixelFrames {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    static func withView<T>(_ buffer: CVPixelBuffer, _ body: (PixelView) throws -> T) rethrows -> T? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return try body(PixelView(base: UnsafeRawPointer(base), bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
    }

    /// Draws `image` 1:1 (it must already be the buffer's size) into a cleared premultiplied sRGB BGRA buffer.
    static func draw(_ image: CGImage, into buffer: CVPixelBuffer) throws(MotionError) {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw .writer("lock failed") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: sRGB, bitmapInfo: bitmapInfo)
        else { throw .writer("cannot wrap the pixel buffer") }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }

    /// Dual-background alpha: `buffer` holds the frame over black, `white` over white (both opaque).
    /// alpha = 255 − max channel (W − B); the over-black color is already premultiplied, so it is kept as is.
    static func combineDual(black buffer: CVPixelBuffer, white: CVPixelBuffer) throws(MotionError) {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw .writer("lock failed") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard CVPixelBufferLockBaseAddress(white, .readOnly) == kCVReturnSuccess else { throw .writer("lock failed") }
        defer { CVPixelBufferUnlockBaseAddress(white, .readOnly) }
        guard let b = CVPixelBufferGetBaseAddress(buffer), let wt = CVPixelBufferGetBaseAddress(white) else {
            throw .writer("no base address")
        }
        let rowB = CVPixelBufferGetBytesPerRow(buffer), rowW = CVPixelBufferGetBytesPerRow(white)
        for y in 0..<CVPixelBufferGetHeight(buffer) {
            let pb = b.advanced(by: y * rowB).assumingMemoryBound(to: UInt8.self)
            let pw = wt.advanced(by: y * rowW).assumingMemoryBound(to: UInt8.self)
            for x in 0..<CVPixelBufferGetWidth(buffer) {
                let i = x * 4
                var d = 0
                for c in 0..<3 { d = max(d, Int(pw[i + c]) - Int(pb[i + c])) }
                let a = 255 - min(max(d, 0), 255)
                for c in 0..<3 { pb[i + c] = UInt8(min(Int(pb[i + c]), a)) }
                pb[i + 3] = UInt8(a)
            }
        }
    }

    /// SHA-256 (hex) over the visible bytes of each row (padding excluded).
    static func sha256(_ buffer: CVPixelBuffer) -> String {
        withView(buffer) { v in
            var hasher = SHA256()
            for y in 0..<v.height {
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: v.base.advanced(by: y * v.bytesPerRow),
                                                                    count: v.width * 4))
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } ?? ""
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func writePNG(_ buffer: CVPixelBuffer, to url: URL) {
        let image: CGImage? = withView(buffer) { v in
            let data = Data(bytes: v.base, count: v.bytesPerRow * v.height)
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(width: v.width, height: v.height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: v.bytesPerRow, space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        } ?? nil
        guard let image,
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
