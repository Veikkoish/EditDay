import AVFoundation
import Synchronization

/// The last frame each preview was asked to draw, and from what. A player that is paused and jumps now and then never asks for the picture
/// of the new place, or hands over the footage of the old one with it, most of all while the Mac decodes other video. It says that it
/// jumped all the same (`PreviewItem.settle`).
public enum DrawnFrames {
    public struct Frame: Sendable, Equatable {
        /// Output seconds; negative before the first.
        public var time = -1.0
        /// The footage under it may be of another moment. Also true where that is right: in a clip that is slow or stands still, and in a
        /// transition, where the second clip's footage always says when it begins.
        public var isOld = false
        /// Output second each track's footage is of.
        public var footage: [CMPersistentTrackID: Double] = [:]
        /// How many were asked for so far.
        public var count = 0
    }

    private static let last = Mutex<[UUID: Frame]>([:])

    /// Only these are kept, until `remove`.
    public static func watch(_ renderID: UUID) { last.withLock { $0[renderID] = Frame() } }
    public static func remove(_ renderID: UUID) { last.withLock { _ = $0.removeValue(forKey: renderID) } }
    public static func frame(_ renderID: UUID) -> Frame? { last.withLock { $0[renderID] } }

    static func note(_ renderID: UUID, _ request: AVAsynchronousVideoCompositionRequest) {
        guard frame(renderID) != nil else { return }
        var footage: [CMPersistentTrackID: Double] = [:]
        for id in request.sourceTrackIDs.map(\.int32Value) {
            footage[id] = request.sourceReadOnlyPixelBuffer(byTrackID: id)?.withUnsafeBuffer { Self.time(of: $0) }
        }
        note(renderID, at: request.compositionTime.seconds, footage: footage, frame: request.renderContext.videoComposition.frameDuration.seconds)
    }

    static func note(_ renderID: UUID, at time: Double, footage: [CMPersistentTrackID: Double] = [:], frame: Double = 1.0 / 30) {
        last.withLock { all in
            guard let before = all[renderID] else { return }
            // Footage of fewer frames a second is up to a frame behind. Exactly one behind is only wrong when it is the same as before.
            let isOld = footage.contains { id, of in
                let off = abs(time - of)
                return off > frame + 0.001 || (off > frame - 0.001 && before.footage[id] == of && before.time != time)
            }
            all[renderID] = Frame(time: time, isOld: isOld, footage: footage, count: before.count + 1)
        }
    }

    /// AVFoundation writes on every decoded frame where in the composition it belongs.
    private static func time(of buffer: CVPixelBuffer) -> Double? {
        guard let fields = CVBufferCopyAttachment(buffer, "QTMovieTime" as CFString, nil) as? [String: Any],
              let value = (fields["TimeValue"] as? NSNumber)?.doubleValue, let scale = (fields["TimeScale"] as? NSNumber)?.doubleValue, scale > 0 else { return nil }
        return value / scale
    }
}
