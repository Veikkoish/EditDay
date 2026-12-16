import AVFoundation
import EditDayCore
import Foundation

/// The composed render graph for one `RenderTimeline`: an AVComposition with one video (+ one audio) track per
/// source and a video composition driven by `EditDayCompositor`. Not Sendable (AVFoundation objects): build it
/// and hand it to one consumer (Exporter, AVPlayerItem, AVAssetImageGenerator).
public struct BuiltComposition {
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    /// Composition video tracks (one per source), for AVAssetReaderVideoCompositionOutput.
    public let videoTracks: [AVAssetTrack]
    /// Composition audio tracks (one per source with audio), for AVAssetReaderAudioMixOutput.
    public let audioTracks: [AVAssetTrack]
    public var audioTrackIDs: [CMPersistentTrackID] { audioTracks.map(\.trackID) }
    /// Max source channel count, clamped to 1...2 (mono stays mono).
    public let audioChannels: Int
    public let renderSize: CGSize
    public let renderID: UUID
    public let duration: CMTime
    public let fps: Double
    /// Output range of each segment (in `RenderTimeline.segments` order), on the builder's tick grid.
    let segmentRanges: [CMTimeRange]
}

public enum CompositionBuilder {
    /// Common timescale for every boundary (divisible by 24/25/30/60 fps frame lengths and 29.97's 1001).
    static let timescale: CMTimeScale = 30_000

    static func time(_ seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((seconds * Double(timescale)).rounded()), timescale: timescale)
    }

    /// Output placement of each segment in ticks (same order as `segments`). Each boundary (start, end) is rounded
    /// once and the duration is derived from them; a start within 1 tick of the previous segment's end (in output
    /// order) snaps to it. So back-to-back segments given as arbitrary doubles never overlap or leave 1-tick gaps
    /// (startTicks[i+1] = startTicks[i] + durTicks[i]) and rounding never accumulates drift.
    static func placements(_ segments: [RenderTimeline.Segment]) -> [CMTimeRange] {
        var result = [CMTimeRange](repeating: .zero, count: segments.count)
        let order = segments.indices.sorted { segments[$0].outputStart < segments[$1].outputStart }
        var previousEnd: CMTimeValue?
        for i in order {
            var start = time(segments[i].outputStart).value
            if let end = previousEnd, abs(start - end) <= 1 { start = end }
            let duration = max(1, time(segments[i].outputEnd).value - start)
            result[i] = CMTimeRange(start: CMTime(value: start, timescale: timescale),
                                    duration: CMTime(value: duration, timescale: timescale))
            previousEnd = max(previousEnd ?? 0, start + duration)
        }
        return result
    }

    static func frameDuration(fps: Double) -> CMTime {
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.001 { return CMTime(value: 1, timescale: CMTimeScale(rounded)) }
        return CMTime(value: 1001, timescale: CMTimeScale((fps * 1001).rounded()))
    }

    private struct Source {
        /// Retained for the duration of the build: AVAssetTrack does not keep its asset alive.
        let asset: AVURLAsset
        let video: AVAssetTrack
        let audio: AVAssetTrack?
        let compVideo: AVMutableCompositionTrack
        let compAudio: AVMutableCompositionTrack?
        let transform: CGAffineTransform
        let naturalSize: CGSize
        let channels: Int
    }

    /// Builds the composition. `renderSize` defaults to the timeline size (preview passes 540×960).
    /// `renderID` keys the `OverlayRegistry` entry the compositor uses for captions.
    public static func build(timeline: RenderTimeline, sources: [String: URL], renderSize: CGSize? = nil,
                             renderID: UUID) async throws(RenderError) -> BuiltComposition {
        guard timeline.width > 0, timeline.height > 0, timeline.fps > 0 else {
            throw .invalidTimeline("bad canvas \(timeline.width)x\(timeline.height) @ \(timeline.fps)")
        }
        guard !timeline.segments.isEmpty else { throw .invalidTimeline("no segments") }
        for seg in timeline.segments where !(seg.duration > 0) || seg.sourceIn < 0 || seg.outputStart < 0 {
            throw .invalidTimeline("bad segment \(seg.sourceId) \(seg.sourceIn)-\(seg.sourceOut) @ \(seg.outputStart)")
        }
        let size = renderSize ?? CGSize(width: timeline.width, height: timeline.height)
        let composition = AVMutableComposition()

        var loaded: [String: Source] = [:]
        for seg in timeline.segments where loaded[seg.sourceId] == nil {
            guard let url = sources[seg.sourceId] else { throw .missingSource(id: seg.sourceId) }
            loaded[seg.sourceId] = try await loadSource(url: url, into: composition)
        }

        let placed = placements(timeline.segments)
        var trackEnds: [CMPersistentTrackID: CMTime] = [:]
        for (seg, output) in zip(timeline.segments, placed) {
            guard let src = loaded[seg.sourceId] else { throw .missingSource(id: seg.sourceId) }
            let at = output.start
            let range = CMTimeRange(start: time(seg.sourceIn), duration: output.duration)
            try insert(range, of: src.video, into: src.compVideo, at: at, ends: &trackEnds)
            if let audio = src.audio, let compAudio = src.compAudio {
                try insert(range, of: audio, into: compAudio, at: at, ends: &trackEnds)
            }
        }

        let total = placed.map(\.end).max() ?? .zero
        let instructions = makeInstructions(timeline: timeline, placed: placed, sources: loaded, total: total,
                                            renderID: renderID)
        let config = AVVideoComposition.Configuration(
            colorPrimaries: AVVideoColorPrimaries_ITU_R_709_2,
            colorTransferFunction: AVVideoTransferFunction_ITU_R_709_2,
            colorYCbCrMatrix: AVVideoYCbCrMatrix_ITU_R_709_2,
            customVideoCompositorClass: EditDayCompositor.self,
            frameDuration: frameDuration(fps: timeline.fps),
            instructions: instructions,
            renderSize: size)
        let videoComposition = AVVideoComposition(configuration: config)

        let ordered = uniqueSourceIDs(timeline)
        let channels = ordered.compactMap { loaded[$0] }.filter { $0.audio != nil }.map(\.channels).max() ?? 1
        return BuiltComposition(
            composition: composition, videoComposition: videoComposition,
            videoTracks: ordered.compactMap { loaded[$0]?.compVideo },
            audioTracks: ordered.compactMap { loaded[$0]?.compAudio },
            audioChannels: min(max(channels, 1), 2), renderSize: size, renderID: renderID,
            duration: total, fps: timeline.fps, segmentRanges: placed)
    }

    private static func uniqueSourceIDs(_ timeline: RenderTimeline) -> [String] {
        var seen = Set<String>()
        return timeline.segments.map(\.sourceId).filter { seen.insert($0).inserted }
    }

    private static func loadSource(url: URL, into composition: AVMutableComposition) async throws(RenderError)
        -> Source
    {
        let asset = AVURLAsset(url: url)
        do {
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw RenderError.unreadableSource(path: url.path, message: "no video track")
            }
            let audio = try await asset.loadTracks(withMediaType: .audio).first
            let (transform, natural) = try await video.load(.preferredTransform, .naturalSize)
            var channels = 1
            if let audio, let desc = try await audio.load(.formatDescriptions).first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                channels = Int(asbd.mChannelsPerFrame)
            }
            guard let compVideo = composition.addMutableTrack(
                withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw RenderError.invalidTimeline("cannot add video track") }
            let compAudio = audio == nil ? nil : composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            return Source(asset: asset, video: video, audio: audio, compVideo: compVideo, compAudio: compAudio,
                          transform: transform, naturalSize: natural, channels: channels)
        } catch let error as RenderError {
            throw error
        } catch {
            throw .unreadableSource(path: url.path, message: error.localizedDescription)
        }
    }

    private static func insert(_ range: CMTimeRange, of track: AVAssetTrack, into comp: AVMutableCompositionTrack,
                               at: CMTime, ends: inout [CMPersistentTrackID: CMTime]) throws(RenderError) {
        let end = ends[comp.trackID] ?? .zero
        // `placements` already snapped ≤ 1-tick overlaps; anything left is a real overlap.
        guard at >= end else {
            throw .invalidTimeline("segments overlap at \(at.seconds) s")
        }
        do {
            if at > end { comp.insertEmptyTimeRange(CMTimeRange(start: end, end: at)) }
            try comp.insertTimeRange(range, of: track, at: at)
        } catch {
            throw .invalidTimeline("insert \(range.start.seconds)+\(range.duration.seconds) failed: \(error.localizedDescription)")
        }
        ends[comp.trackID] = at + range.duration
    }

    /// Instructions tile [0, total) with no gaps: one per segment, plus black gap instructions.
    private static func makeInstructions(timeline: RenderTimeline, placed: [CMTimeRange], sources: [String: Source],
                                         total: CMTime, renderID: UUID) -> [EditDayInstruction] {
        let spans = timeline.captions.enumerated().compactMap { i, c -> CaptionSpan? in
            let s = time(c.start), e = time(c.end)
            return e > s ? CaptionSpan(index: i, text: c.text, start: s, end: e) : nil
        }
        func make(_ range: CMTimeRange, _ src: Source?) -> EditDayInstruction {
            EditDayInstruction(
                timeRange: range, trackID: src?.compVideo.trackID ?? kCMPersistentTrackID_Invalid,
                preferredTransform: src?.transform ?? .identity, naturalSize: src?.naturalSize ?? .zero,
                renderID: renderID,
                captions: spans.filter { $0.start < range.end && $0.end > range.start })
        }
        var result: [EditDayInstruction] = []
        var cursor = CMTime.zero
        let segments = zip(timeline.segments, placed).sorted { $0.1.start < $1.1.start }
        for (seg, output) in segments {
            let start = output.start, end = output.end
            if start > cursor { result.append(make(CMTimeRange(start: cursor, end: start), nil)) }
            let from = max(start, cursor)
            if end > from { result.append(make(CMTimeRange(start: from, end: end), sources[seg.sourceId])) }
            cursor = max(cursor, end)
        }
        if total > cursor { result.append(make(CMTimeRange(start: cursor, end: total), nil)) }
        return result
    }
}
