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
    /// Set on sound extracted from a camera clip, so word cuts can follow it. See `ExtractedSound`.
    public var origin: SoundOrigin?
    public var level = TrackLevel()
    /// Goes down under speech. Nil = never. See `HeardSpeech`, `DuckCurve`.
    public var duck: AudioDuck?
    /// The volume at moments of the recording, on top of `level`. Nil = the same all the time. See `VolumeCurve`.
    public var volumeKeyframes: [VolumeKeyframe]?
    /// Whether this is somebody speaking. Nil = worked out, see `isVoice`.
    public var voice: Bool?
    /// Set on a sound effect. Nil = music or a recording. See `SoundEffect`.
    public var effect: SoundEffect?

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

    /// The same track under another id, and with another recording if one is given.
    public func copy(id: UUID, asset: String? = nil) -> Self {
        var copy = Self(id: id, name: name, asset: asset ?? self.asset, referenceSource: referenceSource, offset: offset)
        copy.platforms = platforms
        copy.licensedPlatforms = licensedPlatforms
        copy.attribution = attribution
        copy.sourceDuration = sourceDuration
        copy.fades = fades
        copy.trimIn = trimIn
        copy.trimOut = trimOut
        copy.lane = lane
        copy.origin = origin
        copy.level = level
        copy.duck = duck
        copy.volumeKeyframes = volumeKeyframes
        copy.voice = voice
        copy.effect = effect
        return copy
    }
}

public struct ProjectAudio: Codable, Equatable, Sendable {
    public var camera = TrackLevel()
    public var tracks: [ProjectAudioTrack] = []
    /// Loudness of the export in LUFS. Nil = the style's, which only ever makes the sound louder.
    public var loudness: Double?
    /// Makes every voice clearer and more even, 0 to 1. Nil = as recorded. See `VoiceEnhance`.
    public var voiceEnhance: Double?
    public static let loudnessRange = -24.0 ... -9.0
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
