import AVFoundation
import CryptoKit
import Foundation
import ImageIO

/// Disposable PNG posters for local media. Cache failures never prevent generation.
public struct PosterCache: Sendable {
    private static let revision = 1
    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    private struct Key: Encodable {
        var file: ContentHashCache.Fingerprint
        var maxSize: Int
        var videoTime: Double?
        var revision: Int
    }

    public func image(_ url: URL, maxSize: Int = 240, videoTime: Double? = nil) async -> CGImage? {
        guard maxSize > 0, videoTime == nil || (videoTime?.isFinite == true && (videoTime ?? -1) >= 0) else { return nil }
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        guard let before = ContentHashCache.fingerprint(canonical) else { return nil }
        let key = Key(file: before, maxSize: maxSize, videoTime: videoTime.map { ($0 * 1000).rounded() / 1000 }, revision: Self.revision)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(key) else { return nil }
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let cached = directory.appendingPathComponent(name + ".png")
        if let source = CGImageSourceCreateWithURL(cached as CFURL, nil),
           (CGImageSourceGetType(source) as String?) == "public.png",
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
           ContentHashCache.fingerprint(canonical) == before {
            return image
        }
        let image: CGImage?
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: maxSize]
        if videoTime == nil, let source = CGImageSourceCreateWithURL(canonical as CFURL, nil),
           let still = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            image = still
        } else {
            image = await Self.videoPoster(canonical, maxSize: maxSize, time: videoTime)
        }
        guard ContentHashCache.fingerprint(canonical) == before, let image else { return nil }
        if let buffer = CFDataCreateMutable(nil, 0),
           let destination = CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination), let bytes = CFDataGetBytePtr(buffer) {
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(bytes: bytes, count: CFDataGetLength(buffer)).write(to: cached, options: .atomic)
                } catch { /* Cache storage is optional. */ }
            }
        }
        return image
    }

    private static func videoPoster(_ url: URL, maxSize: Int, time: Double?) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSize, height: maxSize)
        generator.requestedTimeToleranceBefore = time == nil ? .positiveInfinity : CMTime(seconds: 1.0 / 30, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = time == nil ? .positiveInfinity : CMTime(seconds: 1.0 / 30, preferredTimescale: 600)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let wanted = duration.isFinite && duration > 0 ? min(time ?? min(1, duration / 2), max(0, duration - 1.0 / 60)) : 0
        for seconds in [wanted, 0] {
            if let frame = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image {
                return frame
            }
        }
        return nil
    }
}
