import AVFoundation
import EditDayCore
import Foundation

/// One caption card as seen by an instruction, in composition time (half-open `[start, end)`).
struct CaptionSpan: Sendable, Equatable {
    let index: Int
    let text: String
    let start: CMTime
    let end: CMTime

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
    /// Video only (a still arrives already cropped from its `LayerProvider`): validated `params.crop` of the
    /// upright frame, applied before cover-fit; slow push applies after.
    var crop: NormalizedRect? = nil
    var mediaOffset: Double = 0
    var pushDuration: Double? = nil
    var transform: OverlayTransform? = nil
    var transformKeyframes: [OverlayKeyframe] = []
    var fades: ClipFades? = nil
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

    /// Composition video track for this range, or `kCMPersistentTrackID_Invalid` for a black gap.
    let trackID: CMPersistentTrackID
    /// The source track's preferredTransform (top-left origin, AVFoundation convention).
    let preferredTransform: CGAffineTransform
    /// The source track's natural (coded display-before-rotation) size.
    let naturalSize: CGSize
    let renderID: UUID
    /// Captions overlapping `timeRange`; the compositor picks the one containing the frame time.
    let captions: [CaptionSpan]
    /// Cutaway covering all of `timeRange`, if any.
    let cutaways: [CutawayLayer]
    var cutaway: CutawayLayer? { cutaways.last }
    /// Layout C: the A frame is masked by its matte track and drawn over the background. Nil for every other layout
    /// (and for gaps or sources without a matte), which renders exactly as before.
    let cutout: CutoutLayer?
    let sections: [CompositionSection]
    /// The cut shown, and the grades this render started with (a preview may replace them, see `LiveGrades`).
    let cutID: String?
    let pictureHidden: Bool
    let grades: GradeSet
    let zoomKeyframes: [ZoomKeyframe]
    /// Marks on the clip's picture, in source seconds.
    let highlights: [PictureHighlight]
    let steady: SteadySet
    let zoomSourceIn: Double
    let zoomOutputStart: Double
    let zoomSpeed: Double
    /// Tracks that were not recorded in Rec.709.
    let colors: [CMPersistentTrackID: RecordedColor]

    /// The second of the source shown at `time`.
    func sourceTime(at time: CMTime) -> Double { zoomSourceIn + (time.seconds - zoomOutputStart) * zoomSpeed }

    func zoom(at time: CMTime) -> Double {
        ZoomKeyframe.scale(at: sourceTime(at: time), keys: zoomKeyframes)
    }

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, preferredTransform: CGAffineTransform,
         naturalSize: CGSize, renderID: UUID, captions: [CaptionSpan], cutaways: [CutawayLayer] = [],
         cutout: CutoutLayer? = nil, sections: [CompositionSection] = [], cutID: String? = nil, pictureHidden: Bool = false, grades: GradeSet = GradeSet(),
         zoomKeyframes: [ZoomKeyframe] = [], zoomSourceIn: Double = 0, zoomOutputStart: Double = 0, zoomSpeed: Double = 1,
         highlights: [PictureHighlight] = [], steady: SteadySet = SteadySet(),
         colors: [CMPersistentTrackID: RecordedColor] = [:]) {
        self.colors = colors
        self.highlights = highlights
        self.steady = steady
        self.timeRange = timeRange
        self.trackID = trackID
        self.preferredTransform = preferredTransform
        self.naturalSize = naturalSize
        self.renderID = renderID
        self.captions = captions
        self.cutaways = cutaways
        self.cutout = cutout
        self.sections = sections
        self.cutID = cutID
        self.pictureHidden = pictureHidden
        self.grades = grades
        self.zoomKeyframes = ZoomKeyframe.ordered(zoomKeyframes)
        self.zoomSourceIn = zoomSourceIn
        self.zoomOutputStart = zoomOutputStart
        self.zoomSpeed = zoomSpeed
    }

    var requiredSourceTrackIDs: [NSValue]? {
        var ids: [NSValue] = []
        if trackID != kCMPersistentTrackID_Invalid { ids.append(NSNumber(value: trackID)) }
        for b in cutaways.compactMap({ $0.trackID }) { ids.append(NSNumber(value: b)) }
        if let cutout {
            ids.append(NSNumber(value: cutout.matte.trackID))
            if let bg = cutout.background?.trackID { ids.append(NSNumber(value: bg)) }
        }
        return ids
    }
}
