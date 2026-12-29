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
        /// Crop mode from the cut (`center` default). Every mode shows the middle, unless `followsFace` or `fits`.
        public var cropMode: String
        /// The framing goes with the speaker's face (`Crop.follow`).
        public var followsFace: Bool?
        public var fits: Bool { cropMode == Crop.fit }
        public var includeAudio: Bool?
        /// Playback speed multiplier (1 = real time).
        public var speed: Double = 1
        /// As in `Cut.ramp`.
        public var ramp: SpeedRamp?
        public var pace: Pace { freeze == nil ? Pace(speed: speed, ramp: ramp) : .normal }
        /// As in `Cut.freeze`.
        public var freeze: Double?
        public var adjust: ColorAdjust?
        /// As in `Cut.videoGrade`.
        public var videoGrade: Bool?
        public var takesVideoGrade: Bool { videoGrade ?? true }
        /// The cut it shows, so a preview can regrade it while it plays.
        public var cutID: String?
        public var zoomKeyframes: [ZoomKeyframe]?
        /// Valid marks on the picture, in source seconds; nil when there are none.
        public var highlights: [PictureHighlight]?
        public var stabilize: Stabilization?
        /// Valid, and only where no zoom keys say otherwise.
        public var punchIn: PunchIn?
        /// The picture is not drawn; the sound plays on.
        public var hidden: Bool?
        /// From the segment before (`joins` says what is drawn).
        public var transition: ClipTransition?
        /// Valid, and only when they change the picture.
        public var transform: OverlayTransform?
        public var fades: ClipFades?
        public var orientation: ClipOrientation?
        /// Only what is drawn: nil for unknown kinds.
        public var backdrop: ClipBackdrop?
        public init(sourceId: String, sourceIn: Double, sourceOut: Double, outputStart: Double, cropMode: String = "center") {
            self.init(sourceId: sourceId, sourceIn: sourceIn, sourceOut: sourceOut, outputStart: outputStart,
                      cropMode: cropMode, includeAudio: nil)
        }
        public init(sourceId: String, sourceIn: Double, sourceOut: Double, outputStart: Double, cropMode: String = "center",
                    includeAudio: Bool?, speed: Double = 1, adjust: ColorAdjust? = nil, zoomKeyframes: [ZoomKeyframe]? = nil) {
            self.sourceId = sourceId; self.sourceIn = sourceIn; self.sourceOut = sourceOut
            self.outputStart = outputStart; self.cropMode = cropMode
            self.includeAudio = includeAudio
            self.speed = PlaybackSpeed.clamp(speed); self.adjust = adjust; self.zoomKeyframes = zoomKeyframes
        }
        public var sourceSpan: Double { sourceOut - sourceIn }
        /// What is shown of the source: a still shows one moment of it.
        public var shownRange: ClosedRange<Double> { freeze.map { $0...$0 } ?? sourceIn...max(sourceIn, sourceOut) }
        public var duration: Double { pace.length(from: sourceIn, to: sourceOut) }
        public var outputEnd: Double { outputStart + duration }
    }

    /// A caption card in output time.
    public struct Caption: Codable, Sendable, Equatable {
        struct Token: Codable, Equatable, Sendable {
            var text: String
            var start: Double
            /// Drawn in the keyword color. Kept here, so that a caption the user moved or split keeps its marks.
            var keyword: Bool?
            /// The transcript word it came from. Only for generated captions, never saved.
            var word: Int?

            private enum CodingKeys: String, CodingKey { case text, start, keyword }

            init(text: String, start: Double, keyword: Bool? = nil, word: Int? = nil) {
                self.text = text; self.start = start; self.keyword = keyword; self.word = word
            }
        }
        /// The words and when each is said, in output time. Nil when that is not known (older captions typed by hand).
        var tokens: [Token]?
        var origin: String?
        var identity: String?
        var manual: Bool?
        public var id: String { identity ?? "caption-\(start)" }
        /// Kept on the timeline, not drawn (manual cards only; a generated one is hidden with an empty text).
        public var hidden: Bool?
        public var isManual: Bool { manual == true }
        /// Set only in `translated`: false for a translation, true while the text before it stays. Nil for a caption in its own words.
        public internal(set) var continues: Bool?
        // Equality describes the rendered subtitle, independent of editing metadata.
        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text == rhs.text && lhs.hidden ?? false == rhs.hidden ?? false && lhs.start == rhs.start && lhs.end == rhs.end
                && lhs.markedTokens == rhs.markedTokens && lhs.continues == rhs.continues
        }
        private var markedTokens: [Int] { (tokens ?? []).indices.filter { tokens?[$0].keyword == true } }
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
        public var includeAudio: Bool?
        public var pushDuration: Double?
        private var track: Int?
        private var offset: Double?
        private var manual: Bool?
        public var lane: Int { track ?? 0 }
        public var mediaOffset: Double { offset ?? 0 }
        public var isManual: Bool { manual == true }
        public var assetIn: Double
        /// "slow-push" or nil.
        public var motion: String?
        public var placement: LayerPlacement
        /// Set when it shares the picture with the speaker; `placement` is then its part.
        public var split: SplitLayout?
        /// `params.crop` (photo/video only; nil for motion): the part of the upright asset frame to show, normalized,
        /// top-left origin. Applied before cover-fit. Use `validCrop`: an out-of-range crop is ignored with a note.
        public var crop: NormalizedRect?
        public var transform: OverlayTransform?
        public var transformKeyframes: [OverlayKeyframe]?
        /// What it turns about. nil = its middle.
        public var pivot: OverlayPivot?
        /// Valid, ordered camera keys and valid highlights (photo/video only); nil when there are none.
        public var camera: [CameraKeyframe]?
        public var highlights: [PictureHighlight]?
        /// Video only.
        public var stabilize: Stabilization?
        public var fades: ClipFades?
        /// Only what is drawn: nil for unknown kinds.
        public var animateIn: OverlayAnimation?
        public var animateOut: OverlayAnimation?
        /// A template's graphic that may darken all of the picture behind it. Set only with an animation.
        public var hasBackdrop: Bool?
        public var motionInOut: OverlayMotion { OverlayMotion(in: animateIn, out: animateOut) }
        /// Photo and video only.
        public var adjust: ColorAdjust?
        /// As in the project's `Cutaway.videoGrade`.
        public var videoGrade: Bool?
        public var takesVideoGrade: Bool { kind != "motion" && (videoGrade ?? (kind == "video")) }
        public init(id: String, kind: String, asset: String, outputStart: Double, outputEnd: Double,
                    assetIn: Double = 0, motion: String? = nil, placement: LayerPlacement = .fullFrame,
                    crop: NormalizedRect? = nil, lane: Int = 0, mediaOffset: Double = 0,
                    isManual: Bool = false, pushDuration: Double? = nil, includeAudio: Bool? = nil,
                    transform: OverlayTransform? = nil, fades: ClipFades? = nil, transformKeyframes: [OverlayKeyframe]? = nil,
                    camera: [CameraKeyframe]? = nil, highlights: [PictureHighlight]? = nil) {
            self.camera = camera
            self.highlights = highlights
            self.includeAudio = includeAudio
            self.pushDuration = pushDuration
            track = lane == 0 ? nil : lane
            offset = mediaOffset == 0 ? nil : mediaOffset
            manual = isManual ? true : nil
            self.id = id; self.kind = kind; self.asset = asset
            self.outputStart = outputStart; self.outputEnd = outputEnd
            self.assetIn = assetIn; self.motion = motion; self.placement = placement; self.crop = crop
            self.transform = transform
            self.transformKeyframes = transformKeyframes
            self.fades = fades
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
    public var compositionSections: [CompositionSection] = []
    public var background: Background?
    public var sequenceEnd: Double?
    /// Grade of the whole video: the clips where `takesVideoGrade` holds.
    public var grade: ColorAdjust?
    /// Tables of the LUTs in the grades. Not written: they are in the project's files.
    public var luts: LUTSet = [:]
    /// The whole caption row is off: its cards keep their places, and nothing is drawn or written as subtitles.
    public var captionsHidden: Bool?
    /// Nil when captions stand still.
    public var captionLook: CaptionLook?
    /// When somebody speaks. Set only when a sound goes down under it.
    public var speech: HeardSpeech?
    /// `captions` in the language they are shown in, one for one. Only for drawing and subtitles: edits work on `captions`.
    public var translated: [Caption]?
    public var drawnCaptions: [Caption] { translated ?? captions }
    public var shownCaptions: [Caption] { captionsHidden == true ? [] : drawnCaptions }

    public init(width: Int, height: Int, fps: Double, segments: [Segment], captions: [Caption],
                cutaways: [Cutaway] = [], background: Background? = nil,
                compositionSections: [CompositionSection] = []) {
        self.width = width; self.height = height; self.fps = fps; self.segments = segments; self.captions = captions
        self.compositionSections = compositionSections
        self.cutaways = cutaways; self.background = background
    }

    private enum CodingKeys: String, CodingKey {
        case width, height, fps, segments, captions, cutaways, compositionSections, background, sequenceEnd, grade, captionsHidden, captionLook, speech
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        fps = try c.decode(Double.self, forKey: .fps)
        segments = try c.decode([Segment].self, forKey: .segments)
        captions = try c.decode([Caption].self, forKey: .captions)
        cutaways = try c.decodeIfPresent([Cutaway].self, forKey: .cutaways) ?? []
        compositionSections = try c.decodeIfPresent([CompositionSection].self, forKey: .compositionSections) ?? []
        background = try c.decodeIfPresent(Background.self, forKey: .background)
        sequenceEnd = try c.decodeIfPresent(Double.self, forKey: .sequenceEnd)
        grade = try c.decodeIfPresent(ColorAdjust.self, forKey: .grade)
        captionsHidden = try c.decodeIfPresent(Bool.self, forKey: .captionsHidden)
        captionLook = try c.decodeIfPresent(CaptionLook.self, forKey: .captionLook)
        speech = try c.decodeIfPresent(HeardSpeech.self, forKey: .speech)
    }

    public var duration: Double { max(segments.last?.outputEnd ?? 0, sequenceEnd ?? 0) }
}
