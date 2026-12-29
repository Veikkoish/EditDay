import AVFoundation
import EditDayCore
import Foundation

/// The composed render graph for one `RenderTimeline`: an AVComposition with one video (+ one audio) track per
/// source and a video composition driven by `EditDayCompositor`. Not Sendable (AVFoundation objects): build it
/// and hand it to one consumer (Exporter, AVPlayerItem, AVAssetImageGenerator).
public struct BuiltComposition {
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    /// Composition video tracks (one per source, then one per video cutaway), for
    /// AVAssetReaderVideoCompositionOutput. Every track an instruction requires must be listed here.
    public let videoTracks: [AVAssetTrack]
    /// Composition audio tracks (one per source with audio), for AVAssetReaderAudioMixOutput.
    /// Includes opted-in video clips and imported audio.
    public let audioTracks: [AVAssetTrack]
    public let levels: [CMPersistentTrackID: Float]
    public func audioMix(master: Float = 1) -> AVAudioMix? {
        guard master != 1 || levels.values.contains(where: { $0 != 1 }) || !audioRamps.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            let level = master * (levels[track.trackID] ?? 1)
            parameters.setVolume(level, at: .zero)
            for ramp in audioRamps[track.trackID] ?? [] {
                parameters.setVolumeRamp(fromStartVolume: level * ramp.start, toEndVolume: level * ramp.end,
                                         timeRange: ramp.range)
            }
            return parameters
        }
        return mix
    }
    public var audioTrackIDs: [CMPersistentTrackID] { audioTracks.map(\.trackID) }
    /// Max source channel count, clamped to 1...2 (mono stays mono).
    public let audioChannels: Int
    public let renderSize: CGSize
    public let renderID: UUID
    public let duration: CMTime
    public let fps: Double
    /// Output range of each segment (in `RenderTimeline.segments` order), on the builder's tick grid.
    let segmentRanges: [CMTimeRange]
    let joinRanges: [CMTimeRange]
    /// Audio tracks that jump at every join: camera sound and recordings linked to it. Music and voice-overs run on.
    var cutTrackIDs: Set<CMPersistentTrackID> = []
    /// Output range of each other track that begins or ends in the middle of its recording.
    var trimmedTracks: [CMPersistentTrackID: CMTimeRange] = [:]
    /// Cutaways that were skipped (missing/unreadable asset, unknown kind, empty range), one line each.
    public let cutawayNotes: [String]
    /// Cutaways that made it into the instructions (drawn somewhere in the output).
    public let drawnCutaways: Int
    var audioRamps: [CMPersistentTrackID: [CompositionBuilder.AudioRamp]] = [:]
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

    /// Metadata-only splits should neither restart decoders nor apply extra join fades.
    static func continuousRuns(_ segments: [RenderTimeline.Segment], placed: [CMTimeRange])
        -> [Run] {
        var runs: [Run] = []
        for (segment, output) in zip(segments, placed) {
            if let last = runs.last, last.segment.sourceId == segment.sourceId,
               last.segment.includeAudio == segment.includeAudio,
               last.segment.pace == segment.pace, last.segment.freeze == segment.freeze,
               last.output.end == output.start, time(last.segment.sourceOut) == time(segment.sourceIn) {
                let index = runs.count - 1
                runs[index].segment.sourceOut = segment.sourceOut
                runs[index].output = CMTimeRange(start: last.output.start, end: output.end)
            } else {
                runs.append((segment, output))
            }
        }
        return runs
    }

    /// The same video composition as a new object, which makes a paused player draw its frame again.
    public static func renewed(_ old: AVVideoComposition) -> AVVideoComposition {
        AVVideoComposition(configuration: .init(
            colorPrimaries: old.colorPrimaries, colorTransferFunction: old.colorTransferFunction, colorYCbCrMatrix: old.colorYCbCrMatrix,
            customVideoCompositorClass: old.customVideoCompositorClass, frameDuration: old.frameDuration,
            instructions: old.instructions, renderSize: old.renderSize))
    }

    static func frameDuration(fps: Double) -> CMTime {
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.001 { return CMTime(value: 1, timescale: CMTimeScale(rounded)) }
        return CMTime(value: 1001, timescale: CMTimeScale((fps * 1001).rounded()))
    }

    struct Source {
        /// Retained for the duration of the build: AVAssetTrack does not keep its asset alive.
        let asset: AVURLAsset
        /// Where `audio` is from: the file itself, or its enhanced voice.
        let sound: AVURLAsset
        let video: AVAssetTrack
        let audio: AVAssetTrack?
        let compVideo: AVMutableCompositionTrack
        let compAudio: AVMutableCompositionTrack?
        let transform: CGAffineTransform
        let naturalSize: CGSize
        let footage: CMTimeRange
        let channels: Int
    }

    /// Builds the composition. `renderSize` defaults to the timeline size (preview passes 540×960).
    /// `cutawayAssets` maps `RenderTimeline.Cutaway.id` to the asset file; a missing file skips that cutaway.
    /// `renderID` keys the `OverlayRegistry` entry the compositor uses for captions and stills.
    /// `faces`: per cut, for those that keep the speaker's face in the frame; a cut that is missing shows the middle.
    /// `voice`: enhanced sound to play instead of the files' own, second for second.
    /// `cutout` (layout C) adds a matte track per source and a background; nil (every other layout) adds nothing.
    public static func build(timeline: RenderTimeline, sources: [String: URL], cutawayAssets: [String: URL] = [:],
                             renderSize: CGSize? = nil, renderID: UUID, cutout: CutoutInput? = nil,
                             steady: SteadySet = SteadySet(), faces: [String: FacePath] = [:], audio: ProjectAudio? = nil,
                             projectDir: URL? = nil, voice: VoiceFiles = VoiceFiles()) async throws(RenderError)
        -> BuiltComposition
    {
        guard timeline.width > 0, timeline.height > 0, timeline.fps > 0 else {
            throw .invalidTimeline("bad canvas \(timeline.width)x\(timeline.height) @ \(timeline.fps)")
        }
        // No picture is fine while there is imported audio to play (a voice-over being cleaned up first).
        guard !timeline.segments.isEmpty || audio?.tracks.isEmpty == false else { throw .invalidTimeline("no segments") }
        for seg in timeline.segments where !(seg.duration > 0) || seg.sourceIn < 0 || seg.outputStart < 0 {
            throw .invalidTimeline("bad segment \(seg.sourceId) \(seg.sourceIn)-\(seg.sourceOut) @ \(seg.outputStart)")
        }
        let size = renderSize ?? CGSize(width: timeline.width, height: timeline.height)
        let composition = AVMutableComposition()

        var loaded: [String: Source] = [:]
        for seg in timeline.segments where loaded[seg.sourceId] == nil {
            guard let url = sources[seg.sourceId] else { throw .missingSource(id: seg.sourceId) }
            loaded[seg.sourceId] = try await loadSource(url: url, voice: voice.sources[seg.sourceId], into: composition)
        }

        let placed = placements(timeline.segments)
        var trackEnds: [CMPersistentTrackID: CMTime] = [:]
        var usedAudio = Set<CMPersistentTrackID>()
        let runs = continuousRuns(timeline.segments, placed: placed)
        for run in runs {
            let (seg, output) = run
            guard let src = loaded[seg.sourceId] else { throw .missingSource(id: seg.sourceId) }
            if seg.pace.ramp != nil {
                try await insertRamped(run, src, ends: &trackEnds, usedAudio: &usedAudio)
                continue
            }
            let at = output.start, range = sourceRange(run, of: src.footage)
            try insert(range, of: src.video, into: src.compVideo, at: at, ends: &trackEnds, outputDuration: output.duration)
            if seg.includeAudio != false, seg.freeze == nil, let audio = src.audio, let compAudio = src.compAudio {
                try insert(range, of: audio, into: compAudio, at: at, ends: &trackEnds, outputDuration: output.duration)
                usedAudio.insert(compAudio.trackID)
            }
        }

        let transitions = placeTransitions(timeline, placed: placed)
        let held = heldFrames(transitions, timeline: timeline, runs: runs)
        var heldTracks: [String: AVMutableCompositionTrack] = [:]
        for (id, frames) in held.sorted(by: { $0.key < $1.key }) {
            guard let src = loaded[id] else { continue }
            heldTracks[id] = try await addHeldFrames(frames, of: src.video, into: composition)
        }

        let pictureEnd = placed.map(\.end).max() ?? .zero
        let total = max(pictureEnd, time(timeline.duration))
        if total > pictureEnd {
            composition.insertEmptyTimeRange(CMTimeRange(start: pictureEnd, end: total))
        }
        let cutaways = await loadCutaways(timeline.cutaways, assets: cutawayAssets, into: composition, total: total)
        let cut = await loadCutout(cutout, timeline: timeline, placed: placed, sources: loaded, held: held, into: composition,
                                   total: total)
        // An explicitly requested matte must decode. Pending previews supply no URL.
        for segment in timeline.segments where cutout?.mattes[segment.sourceId] != nil && cut.layers[segment.sourceId] == nil {
            if timeline.compositionSections.contains(where: {
                $0.mode == .cutout && Double($0.startMs) < segment.outputEnd * 1000 && Double($0.endMs) > segment.outputStart * 1000
            }) {
                throw .reader("Cannot read cutout for source \(segment.sourceId). " + cut.notes.joined(separator: " "))
            }
        }
        let instructions = makeInstructions(timeline: timeline, placed: placed, sources: loaded,
                                            cutaways: cutaways.layers, total: total, renderID: renderID,
                                            cutouts: cut.layers, steady: steady, faces: faces, colors: RecordedColor.relabel(composition),
                                            transitions: transitions, heldTracks: heldTracks.mapValues(\.trackID),
                                            heldCutouts: cut.heldLayers)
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
        let extra = try await addAudio(audio, directory: projectDir, composition: composition,
                                       timeline: timeline, duration: total, voice: voice.tracks)
        let cameraTracks = ordered.compactMap { loaded[$0]?.compAudio }.filter { usedAudio.contains($0.trackID) }
        var levels = extra.levels
        for track in cameraTracks { levels[track.trackID] = audio?.camera.volume ?? 1 }
        return BuiltComposition(
            composition: composition, videoComposition: videoComposition,
            videoTracks: ordered.compactMap { loaded[$0]?.compVideo } + cutaways.tracks + cut.tracks
                + heldTracks.sorted { $0.key < $1.key }.map(\.value),
            audioTracks: cameraTracks + cutaways.audio.tracks + extra.tracks, levels: levels,
            audioChannels: min(max(channels, extra.channels, cutaways.audio.channels), 2), renderSize: size, renderID: renderID,
            duration: total, fps: timeline.fps, segmentRanges: placed, joinRanges: runs.map { $0.output },
            cutTrackIDs: Set(cameraTracks.map(\.trackID)).union(extra.linked),
            trimmedTracks: extra.trimmed.merging(cutaways.audio.trimmed) { $1 },
            cutawayNotes: cutaways.notes + cut.notes,
            drawnCutaways: cutaways.layers.count, audioRamps: extra.ramps)
    }

    private static func insertRamped(_ run: Run, _ src: Source, ends: inout [CMPersistentTrackID: CMTime],
                                     usedAudio: inout Set<CMPersistentTrackID>) async throws(RenderError) {
        let (seg, output) = run
        let end = ends[src.compVideo.trackID] ?? .zero
        guard output.start >= end else { throw .invalidTimeline("segments overlap at \(output.start.seconds) s") }
        do {
            if output.start > end { src.compVideo.insertEmptyTimeRange(CMTimeRange(start: end, end: output.start)) }
            try insert(parts(run), of: src.video, footage: src.footage, into: src.compVideo)
        } catch { throw .invalidTimeline("speed ramp at \(output.start.seconds) s: \(error.localizedDescription)") }
        ends[src.compVideo.trackID] = output.end
        guard seg.includeAudio != false, src.audio != nil, let compAudio = src.compAudio else { return }
        let sound = try await RampSound.file(of: src.sound, pace: seg.pace, from: seg.sourceIn, to: seg.sourceOut)
        guard let track = try? await sound.loadTracks(withMediaType: .audio).first else { throw .reader("no sound for the speed ramp") }
        try insert(CMTimeRange(start: .zero, duration: output.duration), of: track, into: compAudio, at: output.start, ends: &ends, outputDuration: output.duration)
        usedAudio.insert(compAudio.trackID)
    }

    private static func uniqueSourceIDs(_ timeline: RenderTimeline) -> [String] {
        var seen = Set<String>()
        return timeline.segments.map(\.sourceId).filter { seen.insert($0).inserted }
    }

    private static func loadSource(url: URL, voice: URL?, into composition: AVMutableComposition) async throws(RenderError)
        -> Source
    {
        let asset = AVURLAsset(url: url)
        do {
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw RenderError.unreadableSource(path: url.path, message: "no video track")
            }
            let sound = voice.map { AVURLAsset(url: $0) } ?? asset
            let audio = try await sound.loadTracks(withMediaType: .audio).first
            let (transform, natural, footage) = try await video.load(.preferredTransform, .naturalSize, .timeRange)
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
            return Source(asset: asset, sound: sound, video: video, audio: audio, compVideo: compVideo, compAudio: compAudio,
                          transform: transform, naturalSize: natural, footage: footage, channels: channels)
        } catch let error as RenderError {
            throw error
        } catch {
            throw .unreadableSource(path: url.path, message: error.localizedDescription)
        }
    }

    private static func insert(_ range: CMTimeRange, of track: AVAssetTrack, into comp: AVMutableCompositionTrack,
                               at: CMTime, ends: inout [CMPersistentTrackID: CMTime],
                               outputDuration: CMTime) throws(RenderError) {
        let end = ends[comp.trackID] ?? .zero
        // `placements` already snapped ≤ 1-tick overlaps; anything left is a real overlap.
        guard at >= end else {
            throw .invalidTimeline("segments overlap at \(at.seconds) s")
        }
        do {
            if at > end { comp.insertEmptyTimeRange(CMTimeRange(start: end, end: at)) }
            try comp.insertTimeRange(range, of: track, at: at)
            if range.duration != outputDuration {
                comp.scaleTimeRange(CMTimeRange(start: at, duration: range.duration), toDuration: outputDuration)
            }
        } catch {
            throw .invalidTimeline("insert \(range.start.seconds)+\(range.duration.seconds) failed: \(error.localizedDescription)")
        }
        ends[comp.trackID] = at + outputDuration
    }
}
