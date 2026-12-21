import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation

/// A preview player item with its render layers (captions, cutaway stills) registered. The overlay is unregistered when this object is
/// released, so keep it alive as long as the item plays and drop it when replacing the item.
///
/// Main-actor isolated, like `AVPlayerItem` itself.
@MainActor
public final class PreviewItem {
    public let playerItem: AVPlayerItem
    /// Project version the item was built from.
    public let projectVersion: Int
    /// Output duration (s).
    public let duration: Double
    /// Source ↔ output mapping of this item (keep it to map the playhead to the next item).
    public let map: TimelineMap
    /// Gain the last final render applied (dB, from `derived/render.json`; 0 if none).
    public let renderGainDB: Double
    /// Volume applied in the preview: `min(1, 10^(gain/20))` (AVAudioMix cannot boost).
    public let volume: Float
    /// True when the final render is louder than the preview can play.
    public var playsAtRawLevel: Bool { renderGainDB > 0.05 }

    /// Keeps the item's layers registered; released (and so unregistered) with the item.
    private let layers: RenderLayers.Registration
    public var renderID: UUID { layers.renderID }

    init(playerItem: AVPlayerItem, layers: RenderLayers.Registration, projectVersion: Int, duration: Double,
         map: TimelineMap, renderGainDB: Double, volume: Float) {
        self.playerItem = playerItem; self.layers = layers; self.projectVersion = projectVersion
        self.duration = duration; self.map = map; self.renderGainDB = renderGainDB; self.volume = volume
    }
}

/// Builds preview player items and still frames with the same TimelineBuilder → CompositionBuilder → compositor
/// path as the export (render size 540×960, layers via `RenderLayers`).
public enum PreviewBuilder {
    public static let renderSize = CGSize(width: 540, height: 960)

    /// Preview volume for a final-render gain in dB.
    public static func volume(forGainDB gain: Double) -> Float {
        Float(min(1, pow(10, gain / 20)))
    }

    @MainActor
    public static func makePlayerItem(_ session: ProjectSession, useProxies: Bool = false) async throws(PipelineError) -> PreviewItem {
        let content = await session.content
        let version = await session.snapshot.version
        return try await makePlayerItem(content: content, projectVersion: version, useProxies: useProxies)
    }

    /// Everything (composition, player item, audio mix) is built in this one function: `BuiltComposition` is not
    /// Sendable, so it never leaves it.
    @MainActor
    public static func makePlayerItem(content: SessionContent, projectVersion: Int, useProxies: Bool = false) async throws(PipelineError)
        -> PreviewItem
    {
        let timeline = content.timeline
        guard !timeline.segments.isEmpty || content.inputs.project.audioMix?.tracks.isEmpty == false else {
            throw .user("nothing to preview: the timeline is empty")
        }
        let cutout = CutoutPreview(content.inputs)
        let layers = RenderLayers.register(inputs: content.inputs, renderID: UUID(), background: cutout.background)
        let built: BuiltComposition
        do {
            let sources: [String: URL]
            if useProxies, let directory = content.inputs.projectDir {
                let inputs = content.inputs
                sources = await Task.detached { PreviewProxies(projectDir: directory).sources(for: inputs) }.value
            } else {
                sources = content.inputs.sources
            }
            built = try await CompositionBuilder.build(timeline: timeline, sources: sources,
                                                       cutawayAssets: content.inputs.cutawayAssets,
                                                       renderSize: renderSize, renderID: layers.renderID,
                                                       cutout: cutout.input, audio: content.inputs.project.audioMix, projectDir: content.inputs.projectDir)
        } catch {
            layers.unregister()
            throw .render(error)
        }
        let item = AVPlayerItem(asset: built.composition)
        // AVPlayer rejects a video composition on an item without video tracks (audio-only timeline).
        if !built.videoTracks.isEmpty { item.videoComposition = built.videoComposition }
        let volume = volume(forGainDB: content.renderGainDB)
        item.audioMix = built.audioMix(master: volume)
        return PreviewItem(playerItem: item, layers: layers, projectVersion: projectVersion,
                           duration: timeline.duration, map: content.map, renderGainDB: content.renderGainDB,
                           volume: volume)
    }
}

/// Still frames of the edited output (for `--snapshot` and thumbnails), with cutaways and captions.
public enum StillFrame {
    public static func image(_ session: ProjectSession, atOutput time: Double,
                             size: CGSize = PreviewBuilder.renderSize) async throws(PipelineError) -> CGImage {
        try await image(content: await session.content, atOutput: time, size: size)
    }

    /// Frame at output time `time` (clamped into the timeline), rendered at `size` through the compositor.
    public static func image(content: SessionContent, atOutput time: Double,
                             size: CGSize = PreviewBuilder.renderSize) async throws(PipelineError) -> CGImage {
        let timeline = content.timeline
        guard !timeline.segments.isEmpty else { throw .user("nothing to show: the timeline is empty") }
        let cutout = CutoutPreview(content.inputs)
        let layers = RenderLayers.register(inputs: content.inputs, renderID: UUID(), background: cutout.background)
        defer { layers.unregister() }  // also keeps the registration alive until the frame is generated
        let built: BuiltComposition
        do {
            built = try await CompositionBuilder.build(timeline: timeline, sources: content.inputs.sources,
                                                       cutawayAssets: content.inputs.cutawayAssets,
                                                       renderSize: size, renderID: layers.renderID,
                                                       cutout: cutout.input, audio: content.inputs.project.audioMix, projectDir: content.inputs.projectDir)
        } catch { throw .render(error) }
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = size
        let frame = 1 / max(timeline.fps, 1)
        let t = min(max(time, 0), max(timeline.duration - frame, 0))
        do {
            let (image, _) = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 30_000))
            return image
        } catch {
            throw .render(.reader("still frame at \(t) s: \(error.localizedDescription)"))
        }
    }
}

/// Layout C for preview and stills: only what already exists (never renders a background or a matte, never
/// writes). Without a matte or background the frame is plain A, as before; `notes` says why.
struct CutoutPreview {
    let background: ResolvedBackground?
    let input: CutoutInput?
    let notes: [String]

    init(_ inputs: RenderInputs) {
        let sections = inputs.timeline.sectionMatteSources
        guard inputs.project.layout == .cutout || !sections.isEmpty, let dir = inputs.projectDir else {
            background = nil; input = nil; notes = []
            return
        }
        let resolved = BackgroundResolver.existing(inputs.project, projectDir: dir)
        let mattes = resolved.background == nil && sections.isEmpty ? [:] : MatteCache.existing(inputs, projectDir: dir)
        background = resolved.background
        input = MatteCache.cutoutInput(background: resolved.background, mattes: mattes)
        if !sections.isSubset(of: mattes.keys) {
            notes = resolved.notes + ["Cutout pending. Showing the backdrop until the person is ready."]
        } else {
            notes = resolved.notes + (resolved.background != nil && mattes.isEmpty
                ? ["cutout: no matte yet (eday render makes it); showing plain A"] : [])
        }
    }
}
