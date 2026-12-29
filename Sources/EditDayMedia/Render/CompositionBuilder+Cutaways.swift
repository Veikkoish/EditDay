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
                                                  box: c.placement.box, split: c.split, mediaOffset: c.mediaOffset,
                                                  pushDuration: c.pushDuration, transform: c.transform,
                                                  transformKeyframes: c.transformKeyframes ?? [], pivot: c.pivot, fades: c.fades,
                                                  inOut: c.motionInOut, camera: c.camera ?? [], highlights: c.highlights ?? []))
                continue
            }
            do {
                let loaded = try await loadVideo(c, url: url, start: start, end: end, into: composition)
                result.layers.append(CutawayLayer(id: c.id, source: loaded.source, start: start, end: loaded.end,
                                                  slowPush: push, box: c.placement.box, split: c.split,
                                                  crop: c.kind == "motion" ? nil : c.validCrop,
                                                  mediaOffset: c.mediaOffset, pushDuration: c.pushDuration, transform: c.transform,
                                                  transformKeyframes: c.transformKeyframes ?? [], pivot: c.pivot, fades: c.fades,
                                                  inOut: c.motionInOut, hasBackdrop: c.hasBackdrop == true,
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
    /// cutaway bounds so that a cutaway covers whole instructions, and likewise at the ends of transitions.
    static func makeInstructions(timeline: RenderTimeline, placed: [CMTimeRange], sources: [String: Source],
                                 cutaways: [CutawayLayer], total: CMTime, renderID: UUID,
                                 cutouts: [String: CutoutLayer] = [:], steady: SteadySet = SteadySet(), faces: [String: FacePath] = [:],
                                 colors: [CMPersistentTrackID: RecordedColor] = [:], transitions: [PlacedTransition] = [],
                                 heldTracks: [String: CMPersistentTrackID] = [:],
                                 heldCutouts: [String: CutoutLayer] = [:]) -> [EditDayInstruction] {
        let spans = timeline.shownCaptions.enumerated().compactMap { i, c -> CaptionSpan? in
            let s = time(c.start), e = time(c.end)
            let words = timeline.animatedWords(of: c)?.map { word in
                var word = word
                word.start = time(word.start).seconds
                return word
            }
            return e > s ? CaptionSpan(index: i, text: c.text, start: s, end: e, words: words) : nil
        }
        let grades = GradeSet(timeline)
        let bounds = Set(cutaways.flatMap { [$0.start, $0.end] } + transitions.flatMap { [$0.range.start, $0.range.end] }).sorted()
        func face(_ segment: RenderTimeline.Segment) -> FacePath? { segment.cutID.flatMap { faces[$0] } }
        func main(_ i: Int, cutout: CutoutLayer?) -> MainClip {
            let segment = timeline.segments[i]
            var clip = MainClip(sources[segment.sourceId], segment: segment, start: placed[i].start, cutout: cutout, facePath: face(segment))
            clip.duration = placed[i].duration.seconds
            for split in timeline.splits(from: segment.outputStart, to: segment.outputEnd) {
                clip.splitFaces[split] = segment.cutID.flatMap { faces[FacePath.key(cut: $0, in: split)] }
            }
            // A transition takes the place of a fade at the same end, or its held frame would be black.
            if transitions.contains(where: { $0.index == i }) { clip.fades?.fadeIn = 0 }
            if transitions.contains(where: { $0.index == i + 1 }) { clip.fades?.fadeOut = 0 }
            return clip
        }
        /// The clip on the other side of a join, on its edge frame.
        func held(_ i: Int, at moment: CMTime) -> MainClip? {
            let segment = timeline.segments[i]
            var clip = main(i, cutout: heldCutouts[segment.sourceId])
            guard clip.isShown, let track = heldTracks[segment.sourceId] else { return nil }
            (clip.trackID, clip.heldAt) = (track, moment)
            return clip
        }
        func layer(_ range: CMTimeRange, segment i: Int?) -> TransitionLayer? {
            guard let i, let t = transitions.first(where: { $0.range.containsTimeRange(range) && ($0.index == i || $0.index == i + 1) }) else { return nil }
            let entering = t.index == i
            return TransitionLayer(transition: t.transition, range: t.range, entering: entering,
                                   other: !t.transition.kind.showsBothClips ? nil
                                       : entering ? held(i - 1, at: t.lastBefore) : held(i + 1, at: t.firstAfter))
        }
        var result: [EditDayInstruction] = []
        func append(_ range: CMTimeRange, _ clip: MainClip = MainClip(), segment: Int? = nil) {
            var cuts = [range.start]
            cuts += bounds.filter { $0 > range.start && $0 < range.end }
            cuts.append(range.end)
            for (a, b) in zip(cuts, cuts.dropFirst()) where b > a {
                let piece = CMTimeRange(start: a, end: b)
                let transition = layer(piece, segment: segment)
                // A held clip may have its layout just past this piece.
                let (from, to) = (transition?.range.start ?? a, transition?.range.end ?? b)
                result.append(EditDayInstruction(
                    timeRange: piece, clip: clip, transition: transition, renderID: renderID,
                    captions: spans.filter { $0.start < b && $0.end > a }, captionLook: timeline.captionLook,
                    cutaways: cutaways.filter { $0.start <= a && a < $0.end },
                    sections: timeline.compositionSections.filter {
                        Double($0.startMs) < to.seconds * 1000 && Double($0.endMs) > from.seconds * 1000
                    }, grades: grades, steady: steady, colors: colors))
            }
        }
        var cursor = CMTime.zero
        for i in timeline.segments.indices.sorted(by: { placed[$0].start < placed[$1].start }) {
            let seg = timeline.segments[i], output = placed[i]
            let start = output.start, end = output.end
            if start > cursor { append(CMTimeRange(start: cursor, end: start)) }
            let from = max(start, cursor)
            if end > from {
                append(CMTimeRange(start: from, end: end), main(i, cutout: cutouts[seg.sourceId]), segment: i)
            }
            cursor = max(cursor, end)
        }
        if total > cursor { append(CMTimeRange(start: cursor, end: total)) }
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
