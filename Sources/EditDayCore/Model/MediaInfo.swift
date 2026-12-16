import Foundation

/// Result of probing a media file. Produced by `EditDayMedia.MediaProbe`, consumed by Pipeline.
/// `rotation` follows the ffprobe display-matrix convention (refs/sim/raw.mp4 = -90).
/// `displaySize` is the size after applying rotation (what the viewer sees).
public struct MediaInfo: Codable, Sendable, Equatable {
    public struct Size: Codable, Sendable, Equatable {
        public var width: Int
        public var height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }

    public var duration: Double
    public var codedSize: Size?
    public var displaySize: Size?
    public var rotation: Int
    public var fps: Double?
    public var hasVideo: Bool
    public var hasAudio: Bool
    public var audioSampleRate: Double?
    public var audioChannels: Int?

    public init(
        duration: Double, codedSize: Size?, displaySize: Size?, rotation: Int, fps: Double?,
        hasVideo: Bool, hasAudio: Bool, audioSampleRate: Double?, audioChannels: Int?
    ) {
        self.duration = duration; self.codedSize = codedSize; self.displaySize = displaySize
        self.rotation = rotation; self.fps = fps; self.hasVideo = hasVideo; self.hasAudio = hasAudio
        self.audioSampleRate = audioSampleRate; self.audioChannels = audioChannels
    }
}
