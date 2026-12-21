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
    /// Duration of the original recording in seconds. Absent in older projects.
    public var sourceDuration: Double?
    public var fades: ClipFades?
    /// Trim, in the recording's own time: playback starts at `trimIn` (default 0) and stops at `trimOut`
    /// (default: the end). `offset` stays the output time of recording time 0, so trimming never moves the audio.
    public var trimIn: Double?
    public var trimOut: Double?
    /// Timeline row (0 = A2). Nil = placed automatically, see `AudioLanes`.
    public var lane: Int?
    public var level = TrackLevel()

    /// End in output time for an independent recording, after trimming.
    public var outputEnd: Double? {
        guard referenceSource == nil, let duration = sourceDuration, duration.isFinite, duration > 0 else { return nil }
        let end = offset + min(duration, trimOut ?? duration)
        let start = max(0, offset + (trimIn ?? 0))
        return end.isFinite && end > start ? end : nil
    }

    public var isTrimValid: Bool {
        let lo = trimIn ?? 0
        return lo.isFinite && lo >= 0 && (trimOut.map { $0.isFinite && $0 > lo } ?? true)
    }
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
