import Foundation

/// A pure description of what to render, in OUTPUT time. Built from project.json + words by
/// `TimelineBuilder` (Core) and consumed by `EditDayMedia.CompositionBuilder` (preview + export).
/// Phase 5+ adds cutaway layers; Phase 7 adds segmentation. Keep it additive.
public struct RenderTimeline: Codable, Sendable, Equatable {
    /// One contiguous piece of a source placed on the output timeline.
    public struct Segment: Codable, Sendable, Equatable {
        public var sourceId: String
        public var sourceIn: Double
        public var sourceOut: Double
        public var outputStart: Double
        /// Crop mode from the cut (`center` default; `auto-face` falls back to center until Vision lands).
        public var cropMode: String
        public init(sourceId: String, sourceIn: Double, sourceOut: Double, outputStart: Double, cropMode: String = "center") {
            self.sourceId = sourceId; self.sourceIn = sourceIn; self.sourceOut = sourceOut
            self.outputStart = outputStart; self.cropMode = cropMode
        }
        public var duration: Double { sourceOut - sourceIn }
        public var outputEnd: Double { outputStart + duration }
    }

    /// A caption card in output time.
    public struct Caption: Codable, Sendable, Equatable {
        public var text: String
        public var start: Double
        public var end: Double
        public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
    }

    public var width: Int
    public var height: Int
    public var fps: Double
    public var segments: [Segment]
    public var captions: [Caption]

    public init(width: Int, height: Int, fps: Double, segments: [Segment], captions: [Caption]) {
        self.width = width; self.height = height; self.fps = fps; self.segments = segments; self.captions = captions
    }

    public var duration: Double { segments.last?.outputEnd ?? 0 }
}
