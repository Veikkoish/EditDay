import AVFoundation
import Foundation

/// One caption card as seen by an instruction, in composition time (half-open `[start, end)`).
struct CaptionSpan: Sendable, Equatable {
    let index: Int
    let text: String
    let start: CMTime
    let end: CMTime

    func contains(_ time: CMTime) -> Bool { time >= start && time < end }
}

/// Custom instruction for one output range (one segment, or a black gap between segments).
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

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, preferredTransform: CGAffineTransform,
         naturalSize: CGSize, renderID: UUID, captions: [CaptionSpan]) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.preferredTransform = preferredTransform
        self.naturalSize = naturalSize
        self.renderID = renderID
        self.captions = captions
    }

    var requiredSourceTrackIDs: [NSValue]? {
        trackID == kCMPersistentTrackID_Invalid ? [] : [NSNumber(value: trackID)]
    }
}
