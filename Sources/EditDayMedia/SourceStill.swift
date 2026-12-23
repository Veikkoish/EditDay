import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// The upright picture of a video file at a moment, or of a photo, as recorded: no grade, no crop, nothing over it.
public enum SourceStill {
    /// At most `maxSize` pixels on its longer side. `time` nil = a photo.
    public static func image(_ url: URL, time: Double?, maxSize: Double) async throws(MediaError) -> CGImage {
        guard let time else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxSize,
                  ] as CFDictionary) else { throw .unreadable(path: url.path, message: "not a picture") }
            return PhotoColor.sRGB(image)
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSize, height: maxSize)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        do {
            return PhotoColor.sRGB(try await generator.image(at: CMTime(seconds: max(0, time), preferredTimescale: 90_000)).image)
        } catch { throw .unreadable(path: url.path, message: "no picture at \(time) s") }
    }
}
