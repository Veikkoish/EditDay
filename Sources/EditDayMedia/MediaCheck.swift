import AVFoundation
import Foundation

/// AVFoundation's blocking properties are deprecated in favour of `load(_:)`, which a synchronous caller off the main
/// thread cannot await. Reached through a protocol they still work, without a warning at every use.
protocol BlockingAsset {
    var duration: CMTime { get }
    var tracks: [AVAssetTrack] { get }
}

extension AVURLAsset: BlockingAsset {}

/// Whether a picture or video can be shown. Blocking: call off the cooperative pool.
public enum MediaCheck {
    public static func opensAsPhoto(_ url: URL) -> Bool { CompositionBuilder.isReadableStill(url) }

    public static func opensAsVideo(_ url: URL) -> Bool {
        let asset: any BlockingAsset = AVURLAsset(url: url)
        return asset.tracks.contains { $0.mediaType == .video }
    }
}
