import CoreGraphics
import Foundation

/// How alike two frames are.
public enum BlenderCompare {
    /// Peak signal-to-noise ratio of the color channels; infinite when they are equal.
    @concurrent
    public static func decibels(_ a: URL, _ b: URL, width: Int, height: Int) async throws(BlenderError) -> Double {
        let (first, second) = (try await pixels(a, width: width, height: height), try await pixels(b, width: width, height: height))
        var sum = 0.0
        for i in first.indices where i % 4 != 3 {
            let d = Double(first[i]) - Double(second[i])
            sum += d * d
        }
        let mean = sum / Double(max(1, width * height * 3))
        return mean == 0 ? .infinity : 10 * log10(255 * 255 / mean)
    }

    private static func pixels(_ url: URL, width: Int, height: Int) async throws(BlenderError) -> [UInt8] {
        let image = try await BlenderEncoder.load(url, width: width, height: height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: PixelFrames.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw .frames("cannot compare \(url.lastPathComponent)") }
        return bytes
    }
}
