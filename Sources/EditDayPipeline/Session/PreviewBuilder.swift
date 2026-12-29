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
        DrawnFrames.watch(layers.renderID)
    }

    deinit {
        LiveGrades.remove(layers.renderID)
        LiveSteady.remove(layers.renderID)
        LivePictures.remove(layers.renderID)
        FrameTap.remove(layers.renderID)
        DrawnFrames.remove(layers.renderID)
    }

    /// Draws with `grades` from the next frame on. Nothing is rebuilt; a paused player also needs `redraw`.
    @MainActor public func regrade(_ grades: GradeSet) { LiveGrades.set(grades, for: layers.renderID) }

    /// Steadies with `steady` from the next frame on, like `regrade`; nil goes back to how it was built.
    @MainActor public func resteady(_ steady: SteadySet?) {
        if let steady { LiveSteady.set(steady, for: layers.renderID) } else { LiveSteady.remove(layers.renderID) }
    }

    /// Shows `pictures` in place of what those overlays look like in the edit, from the next frame on, like `regrade`.
    @MainActor public func show(live pictures: [String: LivePicture]) { LivePictures.set(pictures, for: layers.renderID) }

    /// A paused player only draws again for a video composition it has not seen.
    @MainActor public func redraw() {
        playerItem.videoComposition = playerItem.videoComposition.map(CompositionBuilder.renewed)
    }

    /// Call after a paused `player` has jumped to `time`. Now and then it keeps the picture of where it was and never asks for the new one,
    /// or draws the new one over the footage of where it was. Neither jumping there again nor `redraw` helps then, but a jump two frames
    /// away and back does (from one frame away, that frame's footage may stay). Goes on until the picture is right, or comes out the same
    /// again: then the footage belongs there. True when it jumped.
    @MainActor @discardableResult
    public func settle(_ player: AVPlayer, at time: CMTime, patience: Duration = .milliseconds(500)) async -> Bool {
        guard let frame = playerItem.videoComposition?.frameDuration, frame.seconds > 0 else { return false }
        func number(_ seconds: Double) -> Int { Int((seconds / frame.seconds + 0.01).rounded(.down)) }
        let last = max(0, Int((duration / frame.seconds - 0.01).rounded(.up)) - 1), wanted = min(number(time.seconds), last)
        func isWaiting() -> Bool { !Task.isCancelled && player.rate == 0 && player.currentItem === playerItem }
        let away = CMTimeMultiply(frame, multiplier: Int32(wanted > 1 ? wanted - 2 : min(last, wanted + 2)))
        var count = 0, before: DrawnFrames.Frame?
        for tries in 0..<4 {
            let deadline = ContinuousClock.now + patience
            var drawn: DrawnFrames.Frame?
            while drawn == nil, isWaiting() {
                guard let now = DrawnFrames.frame(renderID) else { return tries > 0 }
                if now.count > count, min(number(now.time), last) == wanted { drawn = now } else if ContinuousClock.now >= deadline { break }
                else { try? await Task.sleep(for: .milliseconds(20)) }
            }
            if let drawn, !drawn.isOld || drawn.footage == before?.footage { return tries > 0 }
            guard last > 0, isWaiting() else { return tries > 0 }
            before = drawn ?? before
            count = DrawnFrames.frame(renderID)?.count ?? 0
            await player.seek(to: away, toleranceBefore: .zero, toleranceAfter: .zero)
            guard isWaiting() else { return true }
            await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        return true
    }

    /// Sends small copies of the frames drawn, or stops.
    @MainActor public func tapFrames(_ send: (@Sendable (FrameTap.Frame) -> Void)?) {
        guard let send else { return FrameTap.remove(layers.renderID) }
        FrameTap.set(for: layers.renderID, send)
    }
}

/// Builds preview player items and still frames with the same TimelineBuilder → CompositionBuilder → compositor
/// path as the export (small, in the project's shape; layers via `RenderLayers`).
public enum PreviewBuilder {
    /// The size the preview, stills and draft renders of `timeline` are drawn at.
    public static func renderSize(_ timeline: RenderTimeline) -> CGSize {
        let size = timeline.format.previewSize
        return CGSize(width: size.width, height: size.height)
    }

    /// Preview volume for a final-render gain in dB.
    public static func volume(forGainDB gain: Double) -> Float {
        Float(min(1, pow(10, gain / 20)))
    }

    @MainActor
    public static func makePlayerItem(_ session: ProjectSession, useProxies: Bool = false,
                                      solo: AudioSolo? = nil) async throws(PipelineError) -> PreviewItem {
        let content = await session.content.hearing(only: solo)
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
        let steady = await SteadySet.load(content.inputs), faces = await FaceCache.load(content.inputs)
        let built: BuiltComposition
        do {
            let sources: [String: URL]
            if useProxies, let directory = content.inputs.projectDir {
                let inputs = content.inputs
                sources = await Task.detached { PreviewProxies(projectDir: directory).sources(for: inputs) }.value
            } else {
                sources = content.inputs.sources
            }
            let inputs = content.inputs, voice = await Task.detached { VoiceCache.existing(inputs) }.value
            built = try await CompositionBuilder.build(timeline: timeline, sources: sources,
                                                       cutawayAssets: content.inputs.cutawayAssets,
                                                       renderSize: renderSize(timeline), renderID: layers.renderID,
                                                       cutout: cutout.input, steady: steady, faces: faces,
                                                       audio: content.inputs.project.audioMix,
                                                       projectDir: content.inputs.projectDir, voice: voice)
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

extension PreviewBuilder {
    /// Footage for trimming one clip, reaching past its current edges. A V1 clip plays alone, its whole take from
    /// the first frame at the clip's speed and look; an overlay plays in the edit, stretched as far as it can go.
    @MainActor
    public static func makeTrimItem(content: SessionContent, target: PrecisionTarget, useProxies: Bool = false) async throws(PipelineError)
        -> PreviewItem
    {
        guard let dir = content.inputs.projectDir else { throw .user("no project folder") }
        let project = try trimProject(content: content, target: target)
        let solo = if case .picture = target { true } else { false }
        let loaded = await Task.detached { () -> Result<SessionContent, PipelineError> in
            do throws(PipelineError) {
                var shown = try SessionContent.load(project: project, projectDir: dir)
                if solo { (shown.inputs.detailed.timeline.captions, shown.inputs.detailed.timeline.translated) = ([], nil) }
                return .success(shown)
            } catch { return .failure(error) }
        }.value
        return try await makePlayerItem(content: try loaded.get(), projectVersion: project.version, useProxies: useProxies)
    }

    static func trimProject(content: SessionContent, target: PrecisionTarget) throws(PipelineError) -> Project {
        var project = content.inputs.project
        switch target {
        case .picture(let id):
            guard var cut = TimelineBuilder.effectiveCuts(project).first(where: { $0.id == id }),
                  let source = project.sources.first(where: { $0.id == cut.source }) else { throw .user("Clip no longer available.") }
            cut.in = 0
            cut.out = max(cut.freeze == nil ? source.duration : FreezeFrame.range.upperBound, cut.out)
            cut.outputStart = nil
            // Its sound would be made anew for all of the recording; nobody listens while trimming.
            if cut.pace.ramp != nil { cut.includeAudio = false }
            // They belong to the clip's ends, which are being chosen here.
            cut.fades = nil
            project.cuts = [cut]
            project.cutaways = []
            project.audioMix = nil
            project.compositionSections = nil
            project.timelineEnd = nil
        case .graphic(let id):
            guard let i = project.cutaways.firstIndex(where: { $0.id == id }),
                  let item = content.editing.cutaways.first(where: { $0.id == id }) else { throw .user("Clip no longer available.") }
            let moving = item.kind == "video" || item.kind == "motion"
            let start = moving ? item.outputStart - item.mediaOffset : 0
            project.cutaways[i].manualRange = max(0, start)...max(content.duration, item.outputEnd + 10)
            if moving { project.cutaways[i].mediaOffset = max(0, -start) }
        case .caption, .audio: break
        }
        return project
    }
}

/// Still frames of the edited output (for `--snapshot` and thumbnails), with cutaways and captions.
public enum StillFrame {
    public static func image(_ session: ProjectSession, atOutput time: Double,
                             size: CGSize? = nil) async throws(PipelineError) -> CGImage {
        try await image(content: await session.content, atOutput: time, size: size)
    }

    /// Frame at output time `time` (clamped into the timeline), rendered at `size` (nil = that of the preview) through the compositor.
    public static func image(content: SessionContent, atOutput time: Double,
                             size: CGSize? = nil) async throws(PipelineError) -> CGImage {
        guard let image = try await images(content: content, atOutput: [time], size: size).first else { throw .user("nothing to show") }
        return image
    }

    /// Several frames from one build of the timeline.
    public static func images(content: SessionContent, atOutput times: [Double],
                              size: CGSize? = nil) async throws(PipelineError) -> [CGImage] {
        let timeline = content.timeline, size = size ?? PreviewBuilder.renderSize(timeline)
        guard !timeline.segments.isEmpty else { throw .user("nothing to show: the timeline is empty") }
        let cutout = CutoutPreview(content.inputs)
        let layers = RenderLayers.register(inputs: content.inputs, renderID: UUID(), background: cutout.background)
        defer { layers.unregister() }  // also keeps the registration alive until the frame is generated
        let steady = await SteadySet.load(content.inputs), faces = await FaceCache.load(content.inputs)
        let built: BuiltComposition
        do {
            built = try await CompositionBuilder.build(timeline: timeline, sources: content.inputs.sources,
                                                       cutawayAssets: content.inputs.cutawayAssets,
                                                       renderSize: size, renderID: layers.renderID,
                                                       cutout: cutout.input, steady: steady, faces: faces,
                                                       audio: content.inputs.project.audioMix,
                                                       projectDir: content.inputs.projectDir)
        } catch { throw .render(error) }
        return try await images(of: built, atOutput: times, timeline: timeline, size: size)
    }

    /// Frames of a composition that is built already.
    static func images(of built: BuiltComposition, atOutput times: [Double], timeline: RenderTimeline,
                       size: CGSize) async throws(PipelineError) -> [CGImage] {
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = size
        let frame = 1 / max(timeline.fps, 1)
        var out: [CGImage] = []
        for time in times {
            let t = min(max(time, 0), max(timeline.duration - frame, 0))
            do {
                out.append(try await generator.image(at: CMTime(seconds: t, preferredTimescale: 30_000)).image)
            } catch {
                throw .render(.reader("still frame at \(t) s: \(error.localizedDescription)"))
            }
        }
        return out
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

extension SteadySet {
    /// What is measured already, read off the main thread.
    static func load(_ inputs: RenderInputs) async -> SteadySet {
        guard !StabilizationCache.wanted(inputs).isEmpty else { return SteadySet() }
        return await Task.detached { StabilizationCache.existing(inputs) }.value
    }
}
