import Foundation

/// A pure description of what to render, in OUTPUT time. Built from project.json + words by
/// `TimelineBuilder` (Core) and consumed by `EditDayMedia.CompositionBuilder` (preview + export).
/// Phase 7 adds segmentation. Keep it additive.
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

    /// A B-roll layer in output time. Ranges do not overlap and are sorted by `outputStart`.
    public struct Cutaway: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        /// "photo", "video" or "motion".
        public var kind: String
        /// Project-relative asset path.
        public var asset: String
        public var outputStart: Double
        public var outputEnd: Double
        /// Seconds into the asset where playback starts (`params.in`).
        public var assetIn: Double
        /// "slow-push" or nil.
        public var motion: String?
        public var placement: LayerPlacement
        /// `params.crop` (photo/video only; nil for motion): the part of the upright asset frame to show, normalized,
        /// top-left origin. Applied before cover-fit. Use `validCrop`: an out-of-range crop is ignored with a note.
        public var crop: NormalizedRect?
        public init(id: String, kind: String, asset: String, outputStart: Double, outputEnd: Double,
                    assetIn: Double = 0, motion: String? = nil, placement: LayerPlacement = .fullFrame,
                    crop: NormalizedRect? = nil) {
            self.id = id; self.kind = kind; self.asset = asset
            self.outputStart = outputStart; self.outputEnd = outputEnd
            self.assetIn = assetIn; self.motion = motion; self.placement = placement; self.crop = crop
        }
        public var duration: Double { outputEnd - outputStart }

        /// Smallest crop side (normalized).
        public static let minCropSide = 0.05

        /// `crop` when it lies inside [0, 1]² with both sides ≥ `minCropSide`, else nil.
        public var validCrop: NormalizedRect? {
            guard let c = crop, [c.x, c.y, c.width, c.height].allSatisfy(\.isFinite),
                  c.x >= 0, c.y >= 0, c.width >= Self.minCropSide, c.height >= Self.minCropSide,
                  c.maxX <= 1 + 1e-9, c.maxY <= 1 + 1e-9 else { return nil }
            return c
        }

        /// Note for a crop that is set but invalid (nil otherwise).
        public var invalidCropNote: String? {
            guard crop != nil, validCrop == nil else { return nil }
            return "cutaway \(id): crop ignored (must lie inside 0–1 with sides ≥ \(Self.minCropSide))"
        }
    }

    public var width: Int
    public var height: Int
    public var fps: Double
    public var segments: [Segment]
    public var captions: [Caption]
    public var cutaways: [Cutaway]
    /// nil unless the project's layout is cutout and it has a usable background.
    public var background: Background?

    public init(width: Int, height: Int, fps: Double, segments: [Segment], captions: [Caption],
                cutaways: [Cutaway] = [], background: Background? = nil) {
        self.width = width; self.height = height; self.fps = fps; self.segments = segments; self.captions = captions
        self.cutaways = cutaways; self.background = background
    }

    private enum CodingKeys: String, CodingKey {
        case width, height, fps, segments, captions, cutaways, background
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        fps = try c.decode(Double.self, forKey: .fps)
        segments = try c.decode([Segment].self, forKey: .segments)
        captions = try c.decode([Caption].self, forKey: .captions)
        cutaways = try c.decodeIfPresent([Cutaway].self, forKey: .cutaways) ?? []
        background = try c.decodeIfPresent(Background.self, forKey: .background)
    }

    public var duration: Double { segments.last?.outputEnd ?? 0 }
}
