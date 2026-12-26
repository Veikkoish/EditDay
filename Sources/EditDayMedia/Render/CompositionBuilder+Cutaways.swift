import AVFoundation
import EditDayCore
import Foundation
import ImageIO

extension CompositionBuilder {
    /// Cutaways ready for the instructions, plus the composition tracks added for video cutaways.
    struct LoadedCutaways {
        var layers: [CutawayLayer] = []
        var tracks: [AVMutableCompositionTrack] = []
        /// Retained for the duration of the build: AVAssetTrack does not keep its asset alive.
        var assets: [AVURLAsset] = []
        var notes: [String] = []
        var audio = AdditionalAudio()
    }

    /// Resolves `timeline.cutaways` (sorted, non-overlapping) on the tick grid, clamped to `[0, total]`.
    /// - photo: no track; the compositor asks the `LayerProvider` for the image.
    /// - video: one composition video track per cutaway; source audio is opt-in. The asset range
    ///   `[assetIn, assetIn + duration]` is clamped to the asset's length and the cutaway ends with it.
    /// - motion: a rendered HEVC-with-alpha piece; same path as video with `assetIn` ignored (always 0). The alpha
    ///   mode comes from the track's format description, so a hand-added alpha `.mov` keeps its alpha as `video`.
    ///   (Unrelated to `Cutaway.motion`, which is the photo camera move "slow-push".)
    /// A missing or unreadable asset, an unknown kind or an empty range skips the cutaway (A shows) with a note.
    static func loadCutaways(_ cutaways: [RenderTimeline.Cutaway], assets: [String: URL],
                             into composition: AVMutableComposition, total: CMTime) async -> LoadedCutaways {
        var result = LoadedCutaways()
        for c in cutaways {
            let start = max(time(c.outputStart), .zero)
            let end = min(time(c.outputEnd), total)
            guard end > start else {
                result.notes.append("cutaway \(c.id) skipped: outside the output")
                continue
            }
            guard c.kind == "photo" || c.kind == "video" || c.kind == "motion" else {
                result.notes.append("cutaway \(c.id) skipped: kind \(c.kind) is not rendered")
                continue
            }
            guard let url = assets[c.id], FileManager.default.fileExists(atPath: url.path) else {
                result.notes.append("cutaway \(c.id) skipped: asset missing (\(c.asset))")
                continue
            }
            let push = c.motion == "slow-push"
            if let note = c.invalidCropNote { result.notes.append(note) }
            if c.kind == "photo" {
                guard isReadableStill(url) else {
                    result.notes.append("cutaway \(c.id) skipped: photo unreadable")
                    continue
                }
                result.layers.append(CutawayLayer(id: c.id, source: .still, start: start, end: end, slowPush: push,
                                                  box: c.placement.box, mediaOffset: c.mediaOffset,
                                                  pushDuration: c.pushDuration, transform: c.transform, transformKeyframes: c.transformKeyframes ?? [], fades: c.fades,
                                                  camera: c.camera ?? [], highlights: c.highlights ?? []))
                continue
            }
            do {
                let loaded = try await loadVideo(c, url: url, start: start, end: end, into: composition)
                result.layers.append(CutawayLayer(id: c.id, source: loaded.source, start: start, end: loaded.end,
                                                  slowPush: push, box: c.placement.box,
                                                  crop: c.kind == "motion" ? nil : c.validCrop,
                                                  mediaOffset: c.mediaOffset, pushDuration: c.pushDuration, transform: c.transform, transformKeyframes: c.transformKeyframes ?? [], fades: c.fades,
                                                  camera: c.kind == "motion" ? [] : c.camera ?? [],
                                                  highlights: c.kind == "motion" ? [] : c.highlights ?? [], footage: loaded.footage))
                result.tracks.append(loaded.track)
                result.assets.append(loaded.asset)
                if c.kind == "video", c.lane < 0, c.includeAudio == true {
                    do {
                        let sound = try await addVideoAudio(asset: loaded.asset, video: loaded.track, composition: composition)
                        result.audio.tracks += sound.tracks
                        result.audio.trimmed.merge(sound.trimmed) { $1 }
                        result.audio.channels = max(result.audio.channels, sound.channels)
                    } catch {
                        result.notes.append("cutaway \(c.id): audio skipped: \(error.localizedDescription)")
                    }
                }
            } catch {
                result.notes.append("cutaway \(c.id) skipped: \(error.description)")
            }
        }
        return result
    }

    /// True when ImageIO sees a complete first image with non-zero dimensions.
    static func isReadableStill(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) >= 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { return false }
        return width > 0 && height > 0
    }

    private struct LoadedVideo {
        let asset: AVURLAsset
        let track: AVMutableCompositionTrack
        let source: CutawayLayer.Source
        let end: CMTime
        let footage: CutawayLayer.Footage
    }

    private static func loadVideo(_ c: RenderTimeline.Cutaway, url: URL, start: CMTime, end: CMTime,
                                  into composition: AVMutableComposition) async throws(CutawayLoadError)
        -> LoadedVideo
    {
        let asset = AVURLAsset(url: url)
        let video: AVAssetTrack
        let transform: CGAffineTransform, natural: CGSize, available: CMTimeRange
        let alpha: CutawayLayer.AlphaMode
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw CutawayLoadError.noVideo
            }
            video = track
            let formats: [CMFormatDescription]
            (transform, natural, available, formats) = try await track.load(
                .preferredTransform, .naturalSize, .timeRange, .formatDescriptions)
            alpha = alphaMode(formats.first)
        } catch let error as CutawayLoadError {
            throw error
        } catch {
            throw .unreadable(error.localizedDescription)
        }
        let base = available.start + time(c.kind == "motion" ? 0 : max(c.assetIn, 0))
        let period = time((available.end - base).seconds)
        guard period.value > 0 else { throw .pastEnd(c.assetIn) }
        let offset = time(max(c.mediaOffset, 0))
        let loops = c.isManual
        let phase = loops ? CMTime(value: offset.value % period.value, timescale: timescale) : offset
        let duration = loops ? end - start : min(end - start, period - phase)
        guard duration > .zero else { throw .pastEnd(c.assetIn) }
        guard let track = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw .unreadable("cannot add a video track") }
        do {
            if start > .zero { track.insertEmptyTimeRange(CMTimeRange(start: .zero, end: start)) }
            var at = start
            var position = phase
            while at < start + duration {
                let length = min(period - position, start + duration - at)
                try track.insertTimeRange(CMTimeRange(start: base + position, duration: length), of: video, at: at)
                at = at + length
                position = .zero
            }
        } catch {
            composition.removeTrack(track)
            throw .unreadable(error.localizedDescription)
        }
        return LoadedVideo(asset: asset, track: track,
                           source: .video(trackID: track.trackID, preferredTransform: transform, naturalSize: natural,
                                          alpha: alpha),
                           end: start + duration,
                           footage: .init(from: base.seconds, phase: phase.seconds, period: period.seconds))
    }

    /// Alpha mode of a video format: `.none` unless the description says it carries alpha; HEVC alpha without an
    /// explicit mode is VideoToolbox's default, straight.
    static func alphaMode(_ format: CMFormatDescription?) -> CutawayLayer.AlphaMode {
        guard let format,
              let ext = CMFormatDescriptionGetExtensions(format) as? [String: Any],
              (ext[kCMFormatDescriptionExtension_ContainsAlphaChannel as String] as? Bool) == true
        else { return .none }
        let mode = ext[kCMFormatDescriptionExtension_AlphaChannelMode as String] as? String
        return mode == (kCMFormatDescriptionAlphaChannelMode_PremultipliedAlpha as String) ? .premultiplied : .straight
    }

    /// Instructions tile [0, total) with no gaps: one per segment, plus black gap instructions, each split at
    /// cutaway bounds so that a cutaway covers whole instructions.
    static func makeInstructions(timeline: RenderTimeline, placed: [CMTimeRange], sources: [String: Source],
                                 cutaways: [CutawayLayer], total: CMTime, renderID: UUID,
                                 cutouts: [String: CutoutLayer] = [:], steady: SteadySet = SteadySet(),
                                 colors: [CMPersistentTrackID: RecordedColor] = [:]) -> [EditDayInstruction] {
        let spans = timeline.shownCaptions.enumerated().compactMap { i, c -> CaptionSpan? in
            let s = time(c.start), e = time(c.end)
            return e > s ? CaptionSpan(index: i, text: c.text, start: s, end: e) : nil
        }
        let grades = GradeSet(timeline)
        let bounds = Set(cutaways.flatMap { [$0.start, $0.end] }).sorted()
        var result: [EditDayInstruction] = []
        func append(_ range: CMTimeRange, _ src: Source?, _ cutout: CutoutLayer? = nil,
                    segment: RenderTimeline.Segment? = nil, placement: CMTimeRange = .zero) {
            var cuts = [range.start]
            cuts += bounds.filter { $0 > range.start && $0 < range.end }
            cuts.append(range.end)
            for (a, b) in zip(cuts, cuts.dropFirst()) where b > a {
                let piece = CMTimeRange(start: a, end: b)
                result.append(EditDayInstruction(
                    timeRange: piece, trackID: src?.compVideo.trackID ?? kCMPersistentTrackID_Invalid,
                    preferredTransform: src?.transform ?? .identity, naturalSize: src?.naturalSize ?? .zero,
                    renderID: renderID,
                    captions: spans.filter { $0.start < b && $0.end > a },
                    cutaways: cutaways.filter { $0.start <= a && a < $0.end }, cutout: src == nil ? nil : cutout,
                    sections: timeline.compositionSections.filter {
                        Double($0.startMs) < b.seconds * 1000 && Double($0.endMs) > a.seconds * 1000
                    }, cutID: segment?.cutID, pictureHidden: segment?.hidden == true, grades: grades,
                    zoomKeyframes: segment?.zoomKeyframes ?? [], zoomSourceIn: segment?.sourceIn ?? 0,
                    zoomOutputStart: placement.start.seconds, zoomSpeed: segment?.speed ?? 1,
                    highlights: segment?.highlights ?? [], steady: steady, colors: colors))
            }
        }
        var cursor = CMTime.zero
        let segments = zip(timeline.segments, placed).sorted { $0.1.start < $1.1.start }
        for (seg, output) in segments {
            let start = output.start, end = output.end
            if start > cursor { append(CMTimeRange(start: cursor, end: start), nil) }
            let from = max(start, cursor)
            if end > from { append(CMTimeRange(start: from, end: end), sources[seg.sourceId], cutouts[seg.sourceId],
                                  segment: seg, placement: output) }
            cursor = max(cursor, end)
        }
        if total > cursor { append(CMTimeRange(start: cursor, end: total), nil) }
        return result
    }
}

/// Why a video cutaway was skipped (reported as a note; never fails the render).
enum CutawayLoadError: Error, CustomStringConvertible {
    case noVideo
    case unreadable(String)
    case pastEnd(Double)
    case tooShort

    var description: String {
        switch self {
        case .noVideo: "asset has no video track"
        case .unreadable(let message): "asset unreadable: \(message)"
        case .pastEnd(let assetIn): "in point \(assetIn) s is past the asset's end"
        case .tooShort: "empty range after clamping to the asset"
        }
    }
}
