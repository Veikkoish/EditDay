import AVFoundation
import EditDayCore
import Foundation

/// One clip of the main track as an instruction draws it: its footage, how that is framed and marked, and its clock.
/// Everything the compositor knows about a main clip is here, so a second one (the other side of a transition) is
/// drawn by the same code.
struct MainClip: Sendable, Equatable {
    /// Composition video track, or `kCMPersistentTrackID_Invalid` for a black gap.
    var trackID = kCMPersistentTrackID_Invalid
    /// The source track's preferredTransform (top-left origin, AVFoundation convention).
    var preferredTransform = CGAffineTransform.identity
    /// The source track's natural (coded display-before-rotation) size.
    var naturalSize = CGSize.zero
    /// The cut shown: its grade, steadying and marks go by it.
    var cutID: String?
    /// The picture is switched off; its sound plays on.
    var hidden = false
    /// Layout C: the A frame is masked by its matte track and drawn over the background. Nil for every other layout
    /// (and for gaps or sources without a matte), which renders exactly as before.
    var cutout: CutoutLayer?
    /// Ordered.
    var zoomKeyframes: [ZoomKeyframe] = []
    /// Where the speaker's face is, when the framing goes with it. Nil = the middle.
    var facePath: FacePath?
    /// The same inside the speaker's part of the split screens it is shown in, for those where the face is known.
    var splitFaces: [SplitLayout: FacePath] = [:]
    var punchIn: PunchIn?
    /// Turned and mirrored inside the frame.
    var orientation = ClipOrientation()
    /// The whole picture lies in the frame, instead of filling it.
    var fits = false
    /// The strength of the blurred copy around a picture that does not cover the canvas. Nil = none.
    var blur: Double?
    /// Where the finished picture lies on the canvas. Nil = it fills it.
    var place: OverlayTransform?
    /// Without those a transition takes the place of. `duration` is the whole clip's, however many instructions draw it.
    var fades: ClipFades?
    var duration = 0.0
    /// Marks on the clip's picture, in source seconds.
    var highlights: [PictureHighlight] = []
    var sourceIn = 0.0
    var outputStart = 0.0
    var pace = Pace.normal
    /// The second of the source it stands still on (a freeze frame). Its zoom and marks run on.
    var freeze: Double?
    /// Set when the clip stands still: it is drawn as at this output time, whatever time it is.
    var heldAt: CMTime?

    init(_ source: CompositionBuilder.Source? = nil, segment: RenderTimeline.Segment? = nil, start: CMTime = .zero, cutout: CutoutLayer? = nil,
         facePath: FacePath? = nil) {
        if let source {
            (trackID, preferredTransform, naturalSize) = (source.compVideo.trackID, source.transform, source.naturalSize)
            self.cutout = cutout
        }
        outputStart = start.seconds
        guard let segment else { return }
        cutID = segment.cutID
        hidden = segment.hidden == true
        self.facePath = facePath
        punchIn = segment.punchIn
        (place, fades, duration) = (segment.transform, segment.fades, segment.duration)
        orientation = segment.orientation ?? ClipOrientation()
        (fits, blur) = (segment.fits, segment.backdrop?.blur)
        zoomKeyframes = ZoomKeyframe.ordered(segment.zoomKeyframes ?? [])
        highlights = segment.highlights ?? []
        (sourceIn, pace, freeze) = (segment.sourceIn, segment.pace, segment.freeze)
    }

    /// Whether there is footage to draw.
    var isShown: Bool { !hidden && trackID != kCMPersistentTrackID_Invalid }

    /// The output time this clip is drawn as at.
    func clock(_ time: CMTime) -> CMTime { heldAt ?? time }

    /// The second of the source shown at `time`.
    func sourceTime(at time: CMTime) -> Double { freeze ?? cutTime(at: time) }

    /// The clock of its zoom keys and marks: the same, except in a freeze frame.
    func cutTime(at time: CMTime) -> Double { pace.source(from: sourceIn, after: clock(time).seconds - outputStart) }

    func zoom(at time: CMTime) -> Double { ZoomKeyframe.scale(at: cutTime(at: time), keys: zoomKeyframes) }

    /// Which part of the upright picture fills the canvas, before its zoom keys. Nil = the middle, drawn as it always was.
    func framing(at time: CMTime, canvas: CGSize) -> CameraView? {
        guard facePath != nil || punchIn != nil || !orientation.isRest || fits else { return nil }
        let picture = uprightSize
        guard picture.height > 0, canvas.height > 0 else { return nil }
        return ClipFraming.view(face: facePath?.center(at: sourceTime(at: time)), punch: punchIn, orientation: orientation, fits: fits,
                                pictureAspect: picture.width / picture.height, frameAspect: canvas.width / canvas.height)
    }

    /// The clip as drawn inside the speaker's part of `split`: the face is kept there, whether or not it is in the whole picture.
    func framed(in split: SplitLayout?) -> MainClip {
        guard let split else { return self }
        var clip = self
        clip.facePath = splitFaces[split]
        return clip
    }

    /// What the blurred copy around it shows: the same, but filling the canvas.
    func blurFraming(at time: CMTime, canvas: CGSize) -> CameraView? {
        guard fits else { return framing(at: time, canvas: canvas) }
        var filling = self
        (filling.fits, filling.punchIn) = (false, nil)
        return filling.framing(at: time, canvas: canvas)
    }

    /// Whether anything of the canvas can be seen around the picture in this layout.
    func leavesRoom(in section: CompositionSection?) -> Bool {
        fits || place.map { !$0.isIdentity } == true || section.map { $0.scale != 1 || $0.centerX != 0.5 || $0.centerY != 0.5 } == true
    }

    /// How much of the picture is there at `time`: 0 at the very edge of a clip that fades.
    func fade(at time: CMTime) -> Double { fades?.gain(at: clock(time).seconds - outputStart, duration: duration) ?? 1 }

    /// Whether the finished picture is drawn as it is.
    func isPlain(at time: CMTime) -> Bool { place == nil && fade(at: time) == 1 }

    var uprightSize: CGSize { CGRect(origin: .zero, size: naturalSize).applying(preferredTransform).size }

    /// Tracks it is drawn from.
    var trackIDs: [CMPersistentTrackID] {
        var ids = trackID == kCMPersistentTrackID_Invalid ? [] : [trackID]
        if let cutout {
            ids.append(cutout.matte.trackID)
            if let background = cutout.background?.trackID { ids.append(background) }
        }
        return ids
    }
}
