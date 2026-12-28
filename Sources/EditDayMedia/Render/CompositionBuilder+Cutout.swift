import AVFoundation
import EditDayCore
import Foundation

/// What a cutout (layout C) render needs from the caller: a person matte per source and one background.
/// The matte is a video in its source's own geometry (coded size, `preferredTransform`, sample times), gray = person.
public struct CutoutInput: Sendable, Equatable {
    public enum Background: Sendable, Equatable {
        /// Drawn from `LayerProvider.background(canvas:)`.
        case still
        /// A muted video track (video or rendered motion), cover-fit to the canvas after `crop`; looped over the
        /// whole output when `loops`, else shown once from 0.
        case video(url: URL, loops: Bool, crop: NormalizedRect?)
    }

    /// Source id → matte file. Sources without one render as plain A.
    public var mattes: [String: URL]
    public var background: Background?

    public init(mattes: [String: URL], background: Background?) {
        self.mattes = mattes
        self.background = background
    }
}

/// The cutout part of one instruction: the A frame's matte track and the background drawn behind the person.
struct CutoutLayer: Sendable, Equatable {
    struct Matte: Sendable, Equatable {
        let trackID: CMPersistentTrackID
        let preferredTransform: CGAffineTransform
        let naturalSize: CGSize
    }

    enum Background: Sendable, Equatable {
        case still
        case video(trackID: CMPersistentTrackID, preferredTransform: CGAffineTransform, naturalSize: CGSize,
                   alpha: CutawayLayer.AlphaMode, crop: NormalizedRect?)

        var trackID: CMPersistentTrackID? {
            if case .video(let id, _, _, _, _) = self { return id }
            return nil
        }
    }

    let matte: Matte
    let background: Background?
}

extension CompositionBuilder {
    /// Composition tracks added for a cutout render, and the per-source layers for the instructions.
    struct LoadedCutout {
        var layers: [String: CutoutLayer] = [:]
        /// The same with the matte of the frames held for transitions.
        var heldLayers: [String: CutoutLayer] = [:]
        var tracks: [AVMutableCompositionTrack] = []
        /// Retained for the duration of the build: AVAssetTrack does not keep its asset alive.
        var assets: [AVURLAsset] = []
        var notes: [String] = []
    }

    /// One muted matte track per source with a matte, inserted with exactly A's segment ranges (so A's time
    /// mapping applies), plus the background track (looped over `[0, total)`). A matte or background that cannot be
    /// used is a note: the affected frames show plain A.
    static func loadCutout(_ input: CutoutInput?, timeline: RenderTimeline, placed: [CMTimeRange],
                           sources: [String: Source], held: [String: [HeldFrame]] = [:],
                           into composition: AVMutableComposition, total: CMTime) async
        -> LoadedCutout
    {
        var result = LoadedCutout()
        guard let input, !input.mattes.isEmpty else { return result }
        var mattes: [String: CutoutLayer.Matte] = [:], heldMattes: [String: CutoutLayer.Matte] = [:]
        for (id, url) in input.mattes.sorted(by: { $0.key < $1.key }) {
            guard let src = sources[id] else { continue }
            let segments = zip(timeline.segments, placed).filter { $0.0.sourceId == id }
            do {
                let loaded = try await loadMatte(url: url, source: src, segments: segments, into: composition)
                mattes[id] = loaded.matte
                result.tracks.append(loaded.track)
                result.assets.append(loaded.asset)
                if let frames = held[id], let video = try? await loaded.asset.loadTracks(withMediaType: .video).first {
                    let track = try await addHeldFrames(frames, of: video, into: composition)
                    heldMattes[id] = CutoutLayer.Matte(trackID: track.trackID, preferredTransform: loaded.matte.preferredTransform,
                                                       naturalSize: loaded.matte.naturalSize)
                    result.tracks.append(track)
                }
            } catch {
                result.notes.append("matte for source \(id) not used: \(String(describing: error))")
            }
        }
        guard !mattes.isEmpty else { return result }
        var background: CutoutLayer.Background?
        switch input.background {
        case .still: background = .still
        case .video(let url, let loops, let crop):
            do {
                let loaded = try await loadBackground(url: url, loops: loops, crop: crop, total: total, into: composition)
                background = loaded.layer
                result.tracks.append(loaded.track)
                result.assets.append(loaded.asset)
            } catch {
                result.notes.append("background not drawn: \(error.description)")
            }
        case nil: background = nil
        }
        for (id, matte) in mattes { result.layers[id] = CutoutLayer(matte: matte, background: background) }
        for (id, matte) in heldMattes { result.heldLayers[id] = CutoutLayer(matte: matte, background: background) }
        return result
    }

    private static func loadMatte(url: URL, source: Source, segments: [Run],
                                  into composition: AVMutableComposition) async throws(CutawayLoadError)
        -> (matte: CutoutLayer.Matte, track: AVMutableCompositionTrack, asset: AVURLAsset)
    {
        let asset = AVURLAsset(url: url)
        let (video, transform, natural, available) = try await videoTrack(asset)
        // A matte of another source (or a stale geometry) would misalign: refuse it.
        guard abs(natural.width * source.naturalSize.height - natural.height * source.naturalSize.width) < 1,
              transform.a == source.transform.a, transform.b == source.transform.b,
              transform.c == source.transform.c, transform.d == source.transform.d
        else { throw .unreadable("geometry differs from the source") }
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw .unreadable("cannot add a video track") }
        var cursor = CMTime.zero
        do {
            for (segment, output) in segments.sorted(by: { $0.output.start < $1.output.start }) {
                let sourceIn = time(segment.sourceIn), speed = segment.speed
                if let moment = segment.freeze {
                    if output.start > cursor { track.insertEmptyTimeRange(CMTimeRange(start: cursor, end: output.start)) }
                    let instant = instant(at: time(moment), of: available)
                    try track.insertTimeRange(instant, of: video, at: output.start)
                    track.scaleTimeRange(CMTimeRange(start: output.start, duration: instant.duration), toDuration: output.duration)
                    cursor = output.end
                    continue
                }
                if segment.pace.ramp != nil {
                    if output.start > cursor { track.insertEmptyTimeRange(CMTimeRange(start: cursor, end: output.start)) }
                    try insert(parts((segment, output)), of: video, footage: available, into: track)
                    cursor = output.end
                    continue
                }
                let wanted = CMTime(value: CMTimeValue((Double(output.duration.value) * speed).rounded()),
                                    timescale: output.duration.timescale)
                let duration = min(wanted, available.end - sourceIn)
                guard duration > .zero else { continue }
                if output.start > cursor { track.insertEmptyTimeRange(CMTimeRange(start: cursor, end: output.start)) }
                try track.insertTimeRange(CMTimeRange(start: sourceIn, duration: duration), of: video, at: output.start)
                var placed = duration
                if speed != 1 {
                    placed = CMTime(value: CMTimeValue((Double(duration.value) / speed).rounded()), timescale: duration.timescale)
                    track.scaleTimeRange(CMTimeRange(start: output.start, duration: duration), toDuration: placed)
                }
                cursor = output.start + placed
            }
        } catch {
            composition.removeTrack(track)
            throw .unreadable(error.localizedDescription)
        }
        return (CutoutLayer.Matte(trackID: track.trackID, preferredTransform: transform, naturalSize: natural), track, asset)
    }

    /// The background clip inserted back to back from 0 until `total` (once when not looping).
    static func loadBackground(url: URL, loops: Bool, crop: NormalizedRect?, total: CMTime,
                               into composition: AVMutableComposition) async throws(CutawayLoadError)
        -> (layer: CutoutLayer.Background, track: AVMutableCompositionTrack, asset: AVURLAsset)
    {
        let asset = AVURLAsset(url: url)
        let (video, transform, natural, available) = try await videoTrack(asset)
        let length = CMTime(value: time(available.duration.seconds).value, timescale: timescale)
        guard length >= frameDuration(fps: 60) else { throw .tooShort }
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw .unreadable("cannot add a video track") }
        var cursor = CMTime.zero
        do {
            while cursor < total {
                let duration = min(length, total - cursor)
                try track.insertTimeRange(CMTimeRange(start: available.start, duration: duration), of: video, at: cursor)
                cursor = cursor + duration
                if !loops { break }
            }
        } catch {
            composition.removeTrack(track)
            throw .unreadable(error.localizedDescription)
        }
        let alpha = alphaMode(try? await video.load(.formatDescriptions).first)
        return (.video(trackID: track.trackID, preferredTransform: transform, naturalSize: natural, alpha: alpha,
                       crop: validCrop(crop)), track, asset)
    }

    /// Same rule as `RenderTimeline.Cutaway.validCrop`: inside [0, 1]² with both sides ≥ `minCropSide`, else nil.
    static func validCrop(_ crop: NormalizedRect?) -> NormalizedRect? {
        RenderTimeline.Cutaway(id: "", kind: "video", asset: "", outputStart: 0, outputEnd: 0, crop: crop).validCrop
    }

    private static func videoTrack(_ asset: AVURLAsset) async throws(CutawayLoadError)
        -> (AVAssetTrack, CGAffineTransform, CGSize, CMTimeRange)
    {
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CutawayLoadError.noVideo }
            let (transform, natural, range) = try await track.load(.preferredTransform, .naturalSize, .timeRange)
            return (track, transform, natural, range)
        } catch let error as CutawayLoadError {
            throw error
        } catch {
            throw .unreadable(error.localizedDescription)
        }
    }
}
