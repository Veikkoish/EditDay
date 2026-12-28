import CoreGraphics
@_exported import struct EditDayMedia.HoverScrubStrip
import EditDayMedia
import Foundation

/// App-facing poster cache; the media module owns decoding and cache invalidation.
public enum MediaPoster {
    /// Fixed-size sample set, independent of timeline zoom. PosterCache reuses decoded frames on disk.
    public static func filmstrip(_ url: URL, from: Double, to: Double, cacheDirectory: URL, count: Int = 7) async -> [CGImage] {
        guard from.isFinite, to.isFinite, from >= 0, to >= from else { return [] }
        let count = min(8, max(1, count))
        let cache = PosterCache(directory: cacheDirectory)
        // A picture that stands still.
        if to == from {
            guard let image = await cache.image(url, maxSize: 160, videoTime: from) else { return [] }
            return Array(repeating: image, count: count)
        }
        var result: [CGImage] = []
        for index in 0..<count {
            guard !Task.isCancelled else { return [] }
            let time = from + (to - from) * (Double(index) + 0.5) / Double(count)
            if let image = await cache.image(url, maxSize: 160, videoTime: time) { result.append(image) }
        }
        return result
    }

    /// Hover-scrub frames for a media tile: in memory only, decoded straight from the file.
    public static func scrubFrames(_ url: URL) async -> HoverScrubStrip? {
        await HoverScrubFrames.shared.cached(url)
    }

    public static func loadScrubFrames(_ url: URL, maxSize: Int = 240) async -> AsyncStream<HoverScrubStrip> {
        await HoverScrubFrames.shared.load(url, maxSize: maxSize)
    }

    public static func image(_ url: URL, cacheDirectory: URL, maxSize: Int = 240) async -> CGImage? {
        await PosterCache(directory: cacheDirectory).image(url, maxSize: maxSize)
    }
}
