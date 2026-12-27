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
    /// Marks on the clip's picture, in source seconds.
    var highlights: [PictureHighlight] = []
    var sourceIn = 0.0
    var outputStart = 0.0
    var speed = 1.0
    /// Set when the clip stands still: it is drawn as at this output time, whatever time it is.
    var heldAt: CMTime?

    init(_ source: CompositionBuilder.Source? = nil, segment: RenderTimeline.Segment? = nil, start: CMTime = .zero, cutout: CutoutLayer? = nil) {
        if let source {
            (trackID, preferredTransform, naturalSize) = (source.compVideo.trackID, source.transform, source.naturalSize)
            self.cutout = cutout
        }
        outputStart = start.seconds
        guard let segment else { return }
        cutID = segment.cutID
        hidden = segment.hidden == true
        zoomKeyframes = ZoomKeyframe.ordered(segment.zoomKeyframes ?? [])
        highlights = segment.highlights ?? []
        (sourceIn, speed) = (segment.sourceIn, segment.speed)
    }

    /// Whether there is footage to draw.
    var isShown: Bool { !hidden && trackID != kCMPersistentTrackID_Invalid }

    /// The output time this clip is drawn as at.
    func clock(_ time: CMTime) -> CMTime { heldAt ?? time }

    /// The second of the source shown at `time`.
    func sourceTime(at time: CMTime) -> Double { sourceIn + (clock(time).seconds - outputStart) * speed }

    func zoom(at time: CMTime) -> Double { ZoomKeyframe.scale(at: sourceTime(at: time), keys: zoomKeyframes) }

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
