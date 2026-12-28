import AVFoundation
import EditDayCore

/// Clips whose speed changes. The picture is laid out as stretches of constant speed, exactly those of the clip's `Pace`; the sound
/// is one file made for the clip (`RampSound`), because AVFoundation drops out for a moment wherever the speed of a sound changes.
extension CompositionBuilder {
    /// A stretch of footage at one speed.
    struct Part: Equatable {
        var source: CMTimeRange
        var output: CMTimeRange
    }

    /// In order, without gaps, filling the run exactly. Every edge is rounded from the start of the clip, so nothing adds up.
    static func parts(_ run: Run) -> [Part] {
        let (segment, output) = run, pace = segment.pace
        guard pace.ramp != nil else { return [Part(source: sourceRange(run), output: output)] }
        let edges = pace.edges(from: segment.sourceIn, to: segment.sourceOut)
        var parts: [Part] = [], (from, start) = (time(segment.sourceIn), output.start)
        for (i, edge) in edges.enumerated().dropFirst() {
            let to = time(edge), end = i == edges.count - 1 ? output.end : output.start + time(pace.length(from: segment.sourceIn, to: edge))
            guard to > from, end > start, end <= output.end else { continue }
            parts.append(Part(source: CMTimeRange(start: from, end: to), output: CMTimeRange(start: start, end: end)))
            (from, start) = (to, end)
        }
        if let last = parts.last, last.output.end < output.end { parts[parts.count - 1].output = CMTimeRange(start: last.output.start, end: output.end) }
        return parts
    }

    /// The parts of a ramped clip on a track that ends where the clip starts. Footage the file does not have is left empty.
    static func insert(_ parts: [Part], of video: AVAssetTrack, footage: CMTimeRange, into track: AVMutableCompositionTrack) throws {
        for part in parts {
            let there = part.source.intersection(footage)
            guard there.duration > .zero else { track.insertEmptyTimeRange(part.output); continue }
            // What is missing at the end stays empty for as long as it would have played.
            let end = there.end == part.source.end ? part.output.end
                : CMTimeMapTimeFromRangeToRange(there.end, fromRange: part.source, toRange: part.output).convertScale(timescale, method: .roundHalfAwayFromZero)
            guard end > part.output.start else { track.insertEmptyTimeRange(part.output); continue }
            try track.insertTimeRange(there, of: video, at: part.output.start)
            let output = CMTimeRange(start: part.output.start, end: end)
            if there.duration != output.duration {
                track.scaleTimeRange(CMTimeRange(start: output.start, duration: there.duration), toDuration: output.duration)
            }
            if end < part.output.end { track.insertEmptyTimeRange(CMTimeRange(start: end, end: part.output.end)) }
        }
    }

    /// Pieces of one ramped clip that still follow each other as one, so that their sound is made in one go and has no seam.
    static func rampsJoined(_ segments: [RenderTimeline.Segment]) -> [RenderTimeline.Segment] {
        segments.reduce(into: []) { list, segment in
            if let last = list.last, segment.pace.ramp != nil, last.pace == segment.pace, last.sourceId == segment.sourceId, last.freeze == nil, segment.freeze == nil,
               abs(last.sourceOut - segment.sourceIn) < 1e-6, abs(last.outputEnd - segment.outputStart) < 1e-6 {
                list[list.count - 1].sourceOut = segment.sourceOut
            } else { list.append(segment) }
        }
    }

    /// Volume steps of footage from `a` to `b` (source seconds), whose sound file runs `offset` seconds behind the footage.
    static func ramps(_ envelope: TrackEnvelope, pace: Pace, from a: Double, to b: Double, offset: Double, outputStart: CMTime) -> [AudioRamp] {
        let edges = pace.edges(from: a, to: b)
        return zip(edges, edges.dropFirst()).flatMap { from, to in
            let length = pace.length(from: from, to: to)
            guard length > 0 else { return [AudioRamp]() }
            return ramps(envelope, sourceStart: CMTime(seconds: from - offset, preferredTimescale: 1_000_000),
                         sourceEnd: CMTime(seconds: to - offset, preferredTimescale: 1_000_000),
                         outputStart: outputStart + time(pace.length(from: a, to: from)), speed: (to - from) / length)
        }
    }
}
