import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation

/// Cheap colour statistics of one video frame, used for the auto-adjust ballpark.
public enum FrameStats {
    public struct Stats: Sendable, Equatable {
        public var red: Double, green: Double, blue: Double
        /// Standard deviation of luma (0...~0.5).
        public var lumaSpread: Double
    }

    /// Samples frames at the given source times (downscaled to 32 px) and averages them. Nil if none decode.
    public static func sample(url: URL, times: [Double]) async -> Stats? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 64, height: 64)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        var stats: [Stats] = []
        for t in times {
            guard let image = try? await generator.image(at: CMTime(seconds: max(0, t), preferredTimescale: 600)).image,
                  let s = analyze(image) else { continue }
            stats.append(s)
        }
        guard !stats.isEmpty else { return nil }
        let n = Double(stats.count)
        return Stats(red: stats.map(\.red).reduce(0, +) / n, green: stats.map(\.green).reduce(0, +) / n,
                     blue: stats.map(\.blue).reduce(0, +) / n, lumaSpread: stats.map(\.lumaSpread).reduce(0, +) / n)
    }

    static func analyze(_ image: CGImage) -> Stats? {
        let w = 32, h = 32
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let drew = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, l = 0.0, l2 = 0.0
        let n = Double(w * h)
        for i in 0..<(w * h) {
            let pr = Double(data[i * 4]) / 255, pg = Double(data[i * 4 + 1]) / 255, pb = Double(data[i * 4 + 2]) / 255
            r += pr; g += pg; b += pb
            let luma = 0.2126 * pr + 0.7152 * pg + 0.0722 * pb
            l += luma; l2 += luma * luma
        }
        let mean = l / n
        return Stats(red: r / n, green: g / n, blue: b / n, lumaSpread: max(0, l2 / n - mean * mean).squareRoot())
    }
}
