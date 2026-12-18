import Foundation

public struct TrackLevel: Codable, Equatable, Sendable {
    public var gainDB: Double = 0
    public var muted = false
    public init() {}
    public var volume: Float { muted ? 0 : Float(pow(10, min(0, max(-60, gainDB)) / 20)) }
}

public struct ProjectAudioTrack: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public let asset: String
    /// If linked to a camera source, offset is relative to that source's uncut audio.
    public var referenceSource: String?
    public var offset: Double
    public var platforms: [String]?
    public var licensedPlatforms: [String]?
    public var attribution: String?
    public var level = TrackLevel()
    public init(id: UUID, name: String, asset: String, referenceSource: String?, offset: Double) {
        self.id = id
        self.name = name
        self.asset = asset
        self.referenceSource = referenceSource
        self.offset = offset
    }
}

public struct ProjectAudio: Codable, Equatable, Sendable {
    public var camera = TrackLevel()
    public var tracks: [ProjectAudioTrack] = []
    public init() {}
}
