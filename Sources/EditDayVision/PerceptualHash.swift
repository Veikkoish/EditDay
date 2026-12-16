import CoreGraphics
import Foundation

/// 64-bit difference hash: the frame is reduced to 9x8 gray and each bit says whether a pixel is brighter than its
/// right neighbour. Visually similar frames differ in few bits (compare with `hamming`).
public enum PerceptualHash {
    public static func dHash(_ image: CGImage) -> UInt64 {
        let w = 9, h = 8
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return 0 }
        var hash: UInt64 = 0
        for y in 0..<h {
            for x in 0..<(w - 1) {
                hash <<= 1
                // A small dead band keeps compression noise in flat areas from flipping bits.
                if Int(pixels[y * w + x]) > Int(pixels[y * w + x + 1]) + 2 { hash |= 1 }
            }
        }
        return hash
    }

    public static func hamming(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    public static func hex(_ hash: UInt64) -> String {
        let s = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    public static func parse(_ hex: String) -> UInt64? { UInt64(hex, radix: 16) }

    /// The largest crop of `image` with aspect `width/height == aspect`, placed at `anchor` (0 = left/top, 1 = right/bottom).
    public static func crop(_ image: CGImage, aspect: Double, anchor: Double) -> CGImage? {
        let w = Double(image.width), h = Double(image.height)
        guard w > 0, h > 0, aspect > 0 else { return nil }
        let cw = min(w, (h * aspect).rounded()), ch = min(h, (w / aspect).rounded())
        return image.cropping(to: CGRect(x: ((w - cw) * anchor).rounded(), y: ((h - ch) * anchor).rounded(), width: cw, height: ch))
    }
}
