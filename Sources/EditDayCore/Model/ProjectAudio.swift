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
    public var fades: ClipFades?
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

    /// A copy with one imported track's level changed (gain clamped to -60...0 dB). Unknown ids change nothing.
    public func updatingTrack(_ id: UUID, gainDB: Double? = nil, muted: Bool? = nil) -> ProjectAudio {
        var copy = self
        guard let index = copy.tracks.firstIndex(where: { $0.id == id }) else { return self }
        if let gainDB, gainDB.isFinite { copy.tracks[index].level.gainDB = min(0, max(-60, gainDB)) }
        if let muted { copy.tracks[index].level.muted = muted }
        return copy
    }
}
