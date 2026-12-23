import AVFoundation
import Foundation

/// AVFoundation's blocking properties are deprecated in favour of `load(_:)`, which a synchronous caller off the main
/// thread cannot await. Reached through a protocol they still work, without a warning at every use.
protocol BlockingAsset {
    var duration: CMTime { get }
    var tracks: [AVAssetTrack] { get }
}

extension AVURLAsset: BlockingAsset {}

private protocol BlockingTrack {
    var timeRange: CMTimeRange { get }
}

extension AVAssetTrack: BlockingTrack {}

/// Whether a picture or video can be shown. Blocking: call off the cooperative pool.
public enum MediaCheck {
    public static func opensAsPhoto(_ url: URL) -> Bool { CompositionBuilder.isReadableStill(url) }

    public static func opensAsVideo(_ url: URL) -> Bool {
        let asset: any BlockingAsset = AVURLAsset(url: url)
        return asset.tracks.contains { $0.mediaType == .video }
    }

    public static func opensAsSound(_ url: URL) -> Bool {
        let asset: any BlockingAsset = AVURLAsset(url: url)
        return asset.tracks.contains { $0.mediaType == .audio }
    }

    /// Where the picture ends (seconds), which can be before the sound does; nil without any picture.
    public static func pictureEnd(_ url: URL) -> Double? {
        let asset: any BlockingAsset = AVURLAsset(url: url)
        let pictures: [any BlockingTrack] = asset.tracks.filter { $0.mediaType == .video }
        return pictures.map { $0.timeRange.end.seconds }.max()
    }
}
