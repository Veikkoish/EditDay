import AVFoundation
import EditDayCore
import Foundation

/// One caption card as seen by an instruction, in composition time (half-open `[start, end)`).
struct CaptionSpan: Sendable, Equatable {
    let index: Int
    let text: String
    let start: CMTime
    let end: CMTime
    /// Set when it is drawn word by word; starts are rounded like `start`.
    var words: [CaptionWord]? = nil

    func contains(_ time: CMTime) -> Bool { time >= start && time < end }
}

/// The cutaway (B roll) drawn over the whole of an instruction's range. Instructions are split at cutaway bounds,
/// so a cutaway either covers an instruction completely or not at all.
struct CutawayLayer: Sendable, Equatable {
    enum Source: Sendable, Equatable {
        /// A photo supplied by `LayerProvider.still(cutawayID:canvas:)`.
        case still
        /// A composition video track (source audio is separately opt-in). `alpha` comes from the asset's
        /// format description (HEVC with alpha for motion pieces); opaque video is `.none`.
        case video(trackID: CMPersistentTrackID, preferredTransform: CGAffineTransform, naturalSize: CGSize,
                   alpha: AlphaMode)
    }

    /// How a video cutaway's decoded BGRA carries alpha. CoreImage treats BGRA as premultiplied, so only
    /// `.straight` needs converting (ADR 0017).
    enum AlphaMode: Sendable, Equatable {
        case none, premultiplied, straight
    }

    let id: String
    let source: Source
    /// The cutaway's full output range (not the instruction's): motion progress is measured over it, so a cutaway
    /// that spans several instructions moves continuously.
    let start: CMTime
    let end: CMTime
    let slowPush: Bool
    /// CANVAS space, top-left origin.
    let box: NormalizedRect
    /// Set when it shares the picture with the speaker; `box` is then its part, and it is never seen outside it.
    var split: SplitLayout? = nil
    /// Video only (a still arrives already cropped from its `LayerProvider`): validated `params.crop` of the
    /// upright frame, applied before cover-fit; slow push applies after.
    var crop: NormalizedRect? = nil
    var mediaOffset: Double = 0
    var pushDuration: Double? = nil
    var transform: OverlayTransform? = nil
    var transformKeyframes: [OverlayKeyframe] = []
    var pivot: OverlayPivot? = nil
    var fades: ClipFades? = nil
    var inOut = OverlayMotion()
    /// The picture's edge is a backdrop, which stays over the whole canvas while the rest moves.
    var hasBackdrop = false
    /// Camera path over the picture inside `box`; empty = the plain cover fit.
    var camera: [CameraKeyframe] = []
    /// Marks drawn on the picture, in picture fractions.
    var highlights: [PictureHighlight] = []
    /// The part of its file a video plays, nil for a still.
    var footage: Footage? = nil

    /// Playback starts `phase` seconds into `from…from + period` and starts over at its end.
    struct Footage: Sendable, Equatable {
        let from: Double, phase: Double, period: Double
    }

    /// The second of the file shown at `time`.
    func fileTime(at time: CMTime) -> Double? {
        footage.map { $0.from + ($0.phase + max(0, (time - start).seconds)).truncatingRemainder(dividingBy: max(1e-3, $0.period)) }
    }

    var trackID: CMPersistentTrackID? {
        if case .video(let id, _, _, _) = source { return id }
        return nil
    }

    /// Seconds since the original overlay began (the time base of its keyframes and highlights).
    func localTime(at time: CMTime) -> Double { (time - start).seconds + mediaOffset }

    var isCroppedVideo: Bool { trackID != nil && crop != nil }

    /// What the camera sees; nil without a camera path.
    func cameraView(at time: CMTime) -> CameraView? {
        camera.isEmpty ? nil : CameraKeyframe.value(at: localTime(at: time), keys: camera)
    }

    func transform(at time: CMTime) -> OverlayTransform {
        OverlayKeyframe.value(at: localTime(at: time), keys: transformKeyframes,
                              fallback: transform ?? OverlayTransform())
    }

    /// What the in and out animations add. They count from the ends of the overlay as shown, like the fades.
    func look(at time: CMTime) -> OverlayLook {
        guard inOut.isDrawn else { return .rest }
        let now = transform(at: time)
        return inOut.look(at: (time - start).seconds, duration: (end - start).seconds,
                          resting: GraphicFootprint.bounds(GraphicFootprint.rect(box, now), of: box, now, pivot: pivot), in: split?.overlay ?? .full)
    }

    /// Slow push: 1.00 → 1.04 over the cutaway (1 when there is no motion).
    func scale(at time: CMTime) -> CGFloat {
        guard slowPush else { return 1 }
        let length = pushDuration ?? (end - start).seconds
        guard length > 0 else { return 1 }
        let p = min(max(localTime(at: time) / length, 0), 1)
        return 1 + 0.04 * p
    }
}

/// Custom instruction for one output range (a segment, a piece of one split at cutaway bounds, or a black gap).
/// Immutable, so it is safely Sendable.
final class EditDayInstruction: NSObject, AVVideoCompositionInstructionProtocol, Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    /// The main clip of this range (a black gap has no track).
    let clip: MainClip
    /// Mixes `clip` with the clip on the other side of the join; nil outside transitions.
    let transition: TransitionLayer?
    let renderID: UUID
    /// Captions overlapping `timeRange`; the compositor picks the one containing the frame time.
    let captions: [CaptionSpan]
    let captionLook: CaptionLook?
    /// Cutaways covering all of `timeRange`.
    let cutaways: [CutawayLayer]
    var cutaway: CutawayLayer? { cutaways.last }
    let sections: [CompositionSection]
    /// The split screen all of this range is shown in: the top overlay's that has one.
    var split: SplitLayout? { cutaways.last { $0.split != nil }?.split }
    /// The grades this render started with (a preview may replace them, see `LiveGrades`).
    let grades: GradeSet
    let steady: SteadySet
    /// Tracks that were not recorded in Rec.709.
    let colors: [CMPersistentTrackID: RecordedColor]

    var trackID: CMPersistentTrackID { clip.trackID }
    var cutout: CutoutLayer? { clip.cutout }

    func zoom(at time: CMTime) -> Double { clip.zoom(at: time) }

    /// The layout in force for a clip at `time`. A clip that is held keeps the one it has on its own side of the join.
    func section(for clip: MainClip, at time: CMTime) -> CompositionSection? {
        // Match the rounded millisecond shown by the inspector, including 33.333 ms frame edges.
        let ms = Int((clip.clock(time).seconds * 1000).rounded())
        return sections.first { $0.startMs <= ms && ms < $0.endMs }
    }

    init(timeRange: CMTimeRange, clip: MainClip, transition: TransitionLayer? = nil, renderID: UUID, captions: [CaptionSpan],
         captionLook: CaptionLook? = nil, cutaways: [CutawayLayer] = [], sections: [CompositionSection] = [], grades: GradeSet = GradeSet(),
         steady: SteadySet = SteadySet(), colors: [CMPersistentTrackID: RecordedColor] = [:]) {
        self.timeRange = timeRange
        self.clip = clip
        self.transition = transition
        self.renderID = renderID
        self.captions = captions
        self.captionLook = captionLook
        self.cutaways = cutaways
        self.sections = sections
        self.grades = grades
        self.steady = steady
        self.colors = colors
    }

    var requiredSourceTrackIDs: [NSValue]? {
        var ids = clip.trackID == kCMPersistentTrackID_Invalid ? [] : [clip.trackID]
        ids += cutaways.compactMap(\.trackID) + clip.trackIDs.dropFirst(ids.count)
        // The two sides can share a background.
        for id in transition?.other?.trackIDs ?? [] where !ids.contains(id) { ids.append(id) }
        return ids.map { NSNumber(value: $0) }
    }
}
