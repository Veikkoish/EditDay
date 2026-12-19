import Foundation

/// A snapshot of overlay definitions. Assets remain in the originating project.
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

    public var originProjectID: String
    public var anchorLane: Int
    public var overlays: [Overlay]

    public init(originProjectID: String, anchorLane: Int, overlays: [Overlay]) {
        self.originProjectID = originProjectID; self.anchorLane = anchorLane; self.overlays = overlays
    }
}
