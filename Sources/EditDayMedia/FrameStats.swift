import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import ImageIO

/// Ungraded small frames of clips, drawn by the real compositor (so HDR footage looks as it does in the edit), and
/// what they measure.
public enum FrameStats {
    /// A moment of a video file, or a photo.
    public struct Shot: Sendable, Hashable {
        public let url: URL
        /// Seconds into the file; nil for a photo.
        public let time: Double?
        public init(url: URL, time: Double?) { self.url = url; self.time = time }
    }

    private static let maxFiles = 4

    /// One image per shot, at most `size`; nil where a file cannot be read.
    public static func frames(_ shots: [Shot], size: CGSize) async -> [CGImage?] {
        await withTaskGroup(of: [(Int, CGImage?)].self) { group in
            let indexed = Array(shots.enumerated())
            var out = [CGImage?](repeating: nil, count: shots.count), running = 0
            for (url, list) in Dictionary(grouping: indexed, by: \.element.url) {
                // Few files at a time: decoders are a limited resource, and one that is refused reads as a broken file.
                if running >= maxFiles, let part = await group.next() { for (i, image) in part { out[i] = image }; running -= 1 }
                running += 1
                group.addTask {
                    let photos = list.filter { $0.element.time == nil }.map { ($0.offset, photo(url, size: size)) }
                    let timed = list.compactMap { item in item.element.time.map { (item.offset, $0) } }
                    return photos + (timed.isEmpty ? [] : await video(url, timed, size: size))
                }
            }
            for await part in group { for (i, image) in part { out[i] = image } }
            return out
        }
    }

    public static func measure(_ image: CGImage) -> FrameMeasure? {
        GradeRenderer.pixels(of: image, width: 96).flatMap { FrameMeasure(rgba: $0.rgba) }
    }

    private static func photo(_ url: URL, size: CGSize) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height),
        ] as CFDictionary).map(PhotoColor.sRGB)
    }

    private static func video(_ url: URL, _ times: [(Int, Double)], size: CGSize) async -> [(Int, CGImage?)] {
        let asset = AVURLAsset(url: url)
        let length = ((try? await asset.load(.duration))?.seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0
        guard length > 0 else { return times.map { ($0.0, nil) } }
        let timeline = RenderTimeline(width: Int(size.width), height: Int(size.height), fps: 30,
                                      segments: [.init(sourceId: "s", sourceIn: 0, sourceOut: length, outputStart: 0)], captions: [])
        guard let built = try? await CompositionBuilder.build(timeline: timeline, sources: ["s": url], renderSize: size, renderID: UUID())
        else { return times.map { ($0.0, nil) } }
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.maximumSize = size
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 4)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 4)
        var out: [(Int, CGImage?)] = []
        for (index, time) in times {
            let at = CMTime(seconds: min(max(0, time), max(0, length - 0.05)), preferredTimescale: 600)
            out.append((index, try? await generator.image(at: at).image))
        }
        return out
    }
}
