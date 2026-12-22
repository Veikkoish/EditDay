import AVFoundation
import EditDayCore
import SwiftUI

/// The picture of a photo or video overlay, small enough for the inspector. Video frames are kept, so selecting a clip
/// again shows it at once.
@MainActor
enum OverlayPicture {
    private static var frames: [String: CGImage] = [:]
    private static let maxSize = 720

    private static func time(_ cutaway: Cutaway) -> Double {
        max(0, (cutaway.params?["in"]?.doubleValue ?? 0) + cutaway.mediaOffset)
    }

    private static func key(_ cutaway: Cutaway, _ url: URL) -> String { "\(time(cutaway)):\(url.path)" }

    /// Without waiting: a photo, or a video frame loaded before.
    static func ready(_ cutaway: Cutaway, in directory: URL) -> CGImage? {
        guard let asset = cutaway.asset else { return nil }
        let url = directory.appendingPathComponent(asset)
        return cutaway.kind == .photo ? Thumbnails.image(url, maxSize: maxSize) : frames[key(cutaway, url)]
    }

    static func load(_ cutaway: Cutaway, in directory: URL) async -> CGImage? {
        if let ready = ready(cutaway, in: directory) { return ready }
        guard let asset = cutaway.asset, cutaway.kind != .photo else { return nil }
        let url = directory.appendingPathComponent(asset)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSize, height: maxSize)
        let t = CMTime(seconds: time(cutaway), preferredTimescale: 600)
        guard let image = try? await generator.image(at: t).image else { return nil }
        if frames.count > 64 { frames.removeAll() }
        frames[key(cutaway, url)] = image
        return image
    }

    /// The part `crop` keeps; the whole picture without one.
    static func cropped(_ image: CGImage, to crop: NormalizedRect?) -> CGImage {
        guard let crop else { return image }
        let w = Double(image.width), h = Double(image.height)
        return image.cropping(to: CGRect(x: crop.x * w, y: crop.y * h, width: crop.width * w, height: crop.height * h)) ?? image
    }
}
