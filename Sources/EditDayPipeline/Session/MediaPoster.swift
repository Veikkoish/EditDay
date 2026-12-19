import CoreGraphics
import EditDayMedia
import Foundation

/// App-facing poster cache; the media module owns decoding and cache invalidation.
public enum MediaPoster {
    /// Fixed-size sample set, independent of timeline zoom. PosterCache reuses decoded frames on disk.
    public static func filmstrip(_ url: URL, from: Double, to: Double, cacheDirectory: URL, count: Int = 7) async -> [CGImage] {
        guard from.isFinite, to.isFinite, from >= 0, to > from else { return [] }
        let count = min(8, max(1, count))
        let cache = PosterCache(directory: cacheDirectory)
        var result: [CGImage] = []
        for index in 0..<count {
            guard !Task.isCancelled else { return [] }
            let time = from + (to - from) * (Double(index) + 0.5) / Double(count)
            if let image = await cache.image(url, maxSize: 160, videoTime: time) { result.append(image) }
        }
        return result
    }

    public static func image(_ url: URL, cacheDirectory: URL, maxSize: Int = 240) async -> CGImage? {
        await PosterCache(directory: cacheDirectory).image(url, maxSize: maxSize)
    }
}
