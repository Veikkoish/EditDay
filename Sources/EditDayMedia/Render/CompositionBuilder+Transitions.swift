import AVFoundation
import EditDayCore
import Foundation

/// A transition as an instruction draws it: how it looks over time, and the other clip.
struct TransitionLayer: Sendable, Equatable {
    let transition: ClipTransition
    /// All of it, not just the instruction's part.
    let range: CMTimeRange
    /// The instruction's own clip is the one that comes in (the half after the join).
    let entering: Bool
    /// The other clip, standing still on its edge frame. Nil when it is never seen.
    let other: MainClip?

    func look(at time: CMTime) -> TransitionLook {
        TransitionLook(transition.kind, at: (time - range.start).seconds / range.duration.seconds)
    }
}

/// Where a transition is drawn, and the moments whose frames are held.
struct PlacedTransition: Equatable {
    let transition: ClipTransition
    /// Index of the segment it leads into; it comes from the one before.
    let index: Int
    let range: CMTimeRange
    let join: CMTime
    /// The last frame of the video before the join, and the first at or after it: what a plain cut shows there.
    let lastBefore: CMTime
    let firstAfter: CMTime
}

/// One frame of a recording that stands still for a while.
struct HeldFrame: Equatable {
    let sourceTime: CMTime
    let output: CMTimeRange
}

extension CompositionBuilder {
    typealias Run = (segment: RenderTimeline.Segment, output: CMTimeRange)

    static func placeTransitions(_ timeline: RenderTimeline, placed: [CMTimeRange]) -> [PlacedTransition] {
        let frame = frameDuration(fps: timeline.fps)
        return timeline.joins.compactMap { join in
            guard join.isDrawn, let transition = join.transition else { return nil }
            let i = join.index, at = placed[i].start
            guard i > 0, placed[i - 1].end == at else { return nil }
            let half = min(time(join.seconds / 2), placed[i - 1].duration, placed[i].duration)
            // Frames of the video, counted from 0.
            var first = Int64((at.seconds / frame.seconds).rounded(.down))
            while CMTimeMultiply(frame, multiplier: Int32(clamping: first)) < at { first += 1 }
            let after = CMTimeMultiply(frame, multiplier: Int32(clamping: first)), before = after - frame
            guard before >= placed[i - 1].start, after < placed[i].end else { return nil }
            return PlacedTransition(transition: transition, index: i, range: CMTimeRange(start: at - half, end: at + half),
                                    join: at, lastBefore: before, firstAfter: after)
        }
    }

    /// The frames to hold, per source, in output order. Footage past a clip's own in and out is never used: after a
    /// rough cut it is the take that was removed.
    static func heldFrames(_ transitions: [PlacedTransition], timeline: RenderTimeline, runs: [Run]) -> [String: [HeldFrame]] {
        var held: [String: [HeldFrame]] = [:]
        func hold(_ segment: RenderTimeline.Segment, at moment: CMTime, over output: CMTimeRange) {
            guard segment.hidden != true, let run = runs.first(where: { $0.output.containsTime(moment) }) else { return }
            // The very mapping the clip itself plays with.
            let part = parts(run).last { $0.output.start <= moment }
            guard let at = run.segment.freeze.map(time) ?? part.map({ CMTimeMapTimeFromRangeToRange(moment, fromRange: $0.output, toRange: $0.source) }) else { return }
            held[segment.sourceId, default: []].append(HeldFrame(sourceTime: at, output: output))
        }
        for t in transitions where t.transition.kind.showsBothClips {
            hold(timeline.segments[t.index], at: t.firstAfter, over: CMTimeRange(start: t.range.start, end: t.join))
            hold(timeline.segments[t.index - 1], at: t.lastBefore, over: CMTimeRange(start: t.join, end: t.range.end))
        }
        return held.mapValues { $0.sorted { $0.output.start < $1.output.start } }
    }

    /// The shortest part of a recording there is: stretched, it is a picture that stands still. `footage`: all of the recording.
    static func instant(at moment: CMTime, of footage: CMTimeRange) -> CMTimeRange {
        let tick = CMTime(value: 1, timescale: timescale)
        return CMTimeRange(start: max(footage.start, min(moment, footage.end - tick)), duration: tick)
    }

    /// The part of the recording a run without a ramp plays; `footage` is all there is of it, for a freeze frame.
    static func sourceRange(_ run: Run, of footage: CMTimeRange? = nil) -> CMTimeRange {
        if let moment = run.segment.freeze { return instant(at: time(moment), of: footage ?? CMTimeRange(start: .zero, end: .positiveInfinity)) }
        let duration = run.segment.speed == 1 ? run.output.duration
            : CMTime(value: CMTimeValue((Double(run.output.duration.value) * run.segment.speed).rounded()), timescale: timescale)
        return CMTimeRange(start: time(run.segment.sourceIn), duration: duration)
    }

    /// A track with each frame stretched over its time: an instant of the recording, played very slowly. It decodes like
    /// any footage, so seeking, playing and exporting all show exactly that frame.
    static func addHeldFrames(_ frames: [HeldFrame], of video: AVAssetTrack, into composition: AVMutableComposition)
        async throws(RenderError) -> AVMutableCompositionTrack
    {
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw .invalidTimeline("cannot add video track") }
        do {
            let footage = try await video.load(.timeRange)
            var end = CMTime.zero
            for frame in frames {
                let start = max(frame.output.start, end)
                guard frame.output.end > start else { continue }
                if start > end { track.insertEmptyTimeRange(CMTimeRange(start: end, end: start)) }
                let instant = instant(at: frame.sourceTime, of: footage)
                try track.insertTimeRange(instant, of: video, at: start)
                track.scaleTimeRange(CMTimeRange(start: start, duration: instant.duration), toDuration: frame.output.end - start)
                end = frame.output.end
            }
        } catch {
            throw .invalidTimeline("transition: \(error.localizedDescription)")
        }
        return track
    }
}
