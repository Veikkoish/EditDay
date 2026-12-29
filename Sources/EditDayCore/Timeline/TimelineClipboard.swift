import Foundation

/// Clips copied from the timeline: overlays, clips of V1 and free sound, with their settings. Files remain in the originating project.
public struct TimelineClipboard: Codable, Sendable, Equatable {
    public struct Overlay: Codable, Sendable, Equatable {
        public var cutaway: Cutaway
        /// Original output start, used to preserve animation timing when moved.
        public var originalStart: Double
        /// Seconds relative to the earliest copied overlay.
        public var range: ClosedRange<Double>
        /// Lane difference from the earliest overlay.
        public var laneOffset: Int

        public init(cutaway: Cutaway, originalStart: Double, range: ClosedRange<Double>, laneOffset: Int) {
            self.cutaway = cutaway; self.originalStart = originalStart; self.range = range; self.laneOffset = laneOffset
        }
    }

    /// Sound at its own place, `start` seconds after the start of the paste. Negative: it begins before the first clip of V1.
    public struct Sound: Codable, Sendable, Equatable {
        public var track: ProjectAudioTrack
        public var start: Double
        public init(track: ProjectAudioTrack, start: Double) { self.track = track; self.start = start }
    }

    public var originProjectID: String
    public var anchorLane: Int
    public var overlays: [Overlay]
    /// Clips of V1 in their order. Gaps between them are not kept.
    public var pictures: [Cut]?
    public var sounds: [Sound]?
    public var count: Int { overlays.count + (pictures?.count ?? 0) + (sounds?.count ?? 0) }

    public init(originProjectID: String, anchorLane: Int, overlays: [Overlay], pictures: [Cut]? = nil, sounds: [Sound]? = nil) {
        self.originProjectID = originProjectID; self.anchorLane = anchorLane; self.overlays = overlays
        self.pictures = pictures; self.sounds = sounds
    }
}
