import Foundation

/// Frame-aligned edits for independent audio tracks. Linked microphone timing follows its source.
public enum AudioTrackEditing {
    public struct Failure: Error, Equatable, Sendable {
        public init() {}
    }

    public static func trim(_ track: ProjectAudioTrack, edge: PrecisionEdge, frame: Int,
                            duration: Double, grid: FrameGrid) throws -> ProjectAudioTrack {
        guard track.referenceSource == nil, duration.isFinite, duration > 0 else { throw Failure() }
        var result = track
        let lo = track.trimIn ?? 0, hi = min(duration, track.trimOut ?? duration)
        let time = grid.seconds(frame) - track.offset
        let minimum = grid.seconds(1)
        if edge == .start {
            result.trimIn = max(0, min(time, hi - minimum))
            if result.trimIn == 0 { result.trimIn = nil }
        } else {
            let end = min(duration, max(lo + minimum, time))
            result.trimOut = end >= duration ? nil : end
        }
        guard result.isTrimValid else { throw Failure() }
        return result
    }

    public static func split(_ track: ProjectAudioTrack, frame: Int, duration: Double,
                             grid: FrameGrid) throws -> (ProjectAudioTrack, ProjectAudioTrack) {
        let time = grid.seconds(frame) - track.offset
        let lo = track.trimIn ?? 0, hi = min(duration, track.trimOut ?? duration)
        guard track.referenceSource == nil, duration.isFinite,
              time - lo >= grid.seconds(1) - 1e-9, hi - time >= grid.seconds(1) - 1e-9 else { throw Failure() }
        var left = track
        left.trimOut = time
        left.fades = track.fades?.halves.left
        var right = ProjectAudioTrack(id: UUID(), name: track.name, asset: track.asset,
                                      referenceSource: track.referenceSource, offset: track.offset)
        right.platforms = track.platforms
        right.licensedPlatforms = track.licensedPlatforms
        right.attribution = track.attribution
        right.sourceDuration = track.sourceDuration
        right.fades = track.fades?.halves.right
        right.level = track.level
        right.lane = track.lane
        right.trimIn = time
        right.trimOut = track.trimOut
        return (left, right)
    }
}
