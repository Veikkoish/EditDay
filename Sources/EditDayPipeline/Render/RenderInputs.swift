import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation

/// Everything a render, preview or still frame needs, loaded from a project folder. Sendable.
///
/// Caption cards: `derived/captions.json` when it is newer than `derived/words.json`, else the style's grouping
/// of the words (same rule as `eday render`).
public struct RenderInputs: Sendable, Equatable {
    public var project: Project
    public var words: WordTranscript?
    /// Grouped cards fed to `TimelineBuilder` (nil without words and captions).
    public var cards: [CaptionCard]?
    public var style: CaptionStyle
    public var audio: AudioTarget
    public var detailed: TimelineBuilder.Detailed
    /// Source id → absolute media URL.
    public var sources: [String: URL]
    /// Where captions are drawn: the platforms' shared safe box for `style` (ADR 0016).
    public var captionPlacement: LayerPlacement
    /// The same for captions on the seam of a split screen, by the height of that seam.
    public var seamPlacements: [Double: LayerPlacement] = [:]
    /// Cutaway id (hidden ones too) → absolute asset URL. The file is not checked for existence, except for
    /// `motion`: `assets/motion/<current hash>.mov` when that file exists (a `prepare`d piece), else the recorded
    /// `asset` (D6: hash-resolved preview assets; nothing is written).
    public var cutawayAssets: [String: URL]
    /// The project folder these inputs were loaded from (mattes and backgrounds resolve against it).
    public var projectDir: URL? = nil
    public var trackSignature: String = ""
    /// What may lie over a video of this shape.
    public var zones: SafeZones

    /// `style` with the size it is drawn at in a video of this shape.
    var drawnStyle: CaptionStyle { style.drawn(on: project.format) }

    public var timeline: RenderTimeline { detailed.timeline }

    /// How and where one caption is drawn. Everything that draws or measures captions asks here.
    func look(of caption: RenderTimeline.Caption) -> CaptionPlace {
        guard let seam = timeline.seam(of: caption), let placement = seamPlacements[seam] else {
            return CaptionPlace(style: drawnStyle, placement: captionPlacement)
        }
        var style = drawnStyle
        style.centerY = seam
        return CaptionPlace(style: style, placement: placement)
    }

    public static func load(projectDir: URL) throws(PipelineError) -> RenderInputs {
        let store = ProjectStore(directory: projectDir)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        return try load(project: project, projectDir: projectDir)
    }

    static func load(projectDir: URL, motionTemplates: URL?) throws(PipelineError) -> RenderInputs {
        let store = ProjectStore(directory: projectDir)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        return try load(project: project, projectDir: projectDir, motionTemplates: motionTemplates)
    }

    /// Loads the project, leaving out the cutaways `excluding` (motion pieces whose render failed) before the
    /// timeline is built, so a stale file of an older hash is never drawn and cannot truncate a neighbour.
    static func load(projectDir: URL, excluding: Set<String>) throws(PipelineError) -> RenderInputs {
        let store = ProjectStore(directory: projectDir)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        return try load(project: project, projectDir: projectDir, motionTemplates: MotionRenderers.templatesDirectory,
                        excluding: excluding)
    }

    /// Loads derived files and style for an already-loaded `project`.
    public static func load(project: Project, projectDir: URL) throws(PipelineError) -> RenderInputs {
        try load(project: project, projectDir: projectDir, motionTemplates: MotionRenderers.templatesDirectory)
    }

    static func load(project: Project, projectDir: URL, motionTemplates: URL?,
                     excluding: Set<String> = []) throws(PipelineError) -> RenderInputs {
        var style: (caption: CaptionStyle, audio: AudioTarget)
        do { style = try StyleLoader.load(name: project.style) } catch { throw .graphics(error) }
        if let size = project.captions.size { style.caption.size = min(0.10, max(0.02, size)) }
        let zones: SafeZones
        do { zones = SafeZones(format: project.format, platforms: try PlatformLoader.loadAll()) } catch { throw .user("cannot load platform safe zones: \(error)") }
        if let y = project.captions.centerY { style.caption.centerY = min(0.9, max(0.1, y)) } else {
            // Styles are made for 9:16; elsewhere the caption goes as far down as there.
            style.caption.centerY = zones.height(style.caption.centerY, from: zones.vertical)
        }
        if let font = project.captions.font { style.caption.font = font }
        if let color = project.captions.color { style.caption.color = color }
        if let color = project.captions.outlineColor { style.caption.outlineColor = color }
        if let width = project.captions.outlineWidth { style.caption.outlineWidth = min(0.4, max(0, width)) }
        if let box = project.captions.box { style.caption.box = box }
        if let highlight = project.captions.highlight { style.caption.highlight = highlight }
        if let color = project.captions.highlightColor { style.caption.highlightColor = color }
        if let pop = project.captions.pop { style.caption.pop = pop }
        if let color = project.captions.keywordColor { style.caption.keywordColor = color }
        if let loudness = project.audioMix?.loudness, loudness.isFinite {
            let range = ProjectAudio.loudnessRange
            style.audio.integratedLUFS = min(range.upperBound, max(range.lowerBound, loudness))
            style.audio.turnsDown = true
        }
        let wordsURL = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        let words: WordTranscript? = FileManager.default.fileExists(atPath: wordsURL.path)
            ? try TranscriptFiles.read(WordTranscript.self, wordsURL) : nil
        var cards: [CaptionCard]?
        if let words {
            let capURL = projectDir.appendingPathComponent(TranscriptFiles.captionsFile)
            let fresh = FileManager.default.fileExists(atPath: capURL.path)
                && (TranscriptFiles.mtime(capURL) ?? .distantPast) > (TranscriptFiles.mtime(wordsURL) ?? .distantFuture)
            let s = style.caption
            cards = fresh
                ? try TranscriptFiles.read([CaptionCard].self, capURL)
                : CaptionGrouper.group(words.words, options: CaptionOptions(style: s, language: words.spoken))
        }
        let shown = project.captions.shown.flatMap { code in project.captions.translations.contains { $0.language == code } ? SpeechLanguage(code) : nil }
        style.caption.language = (shown ?? words?.spoken)?.stored
        // Dropped before mapping, so an escaping cutaway cannot truncate a valid one.
        let outside = Set(project.cutaways.filter { isOutside(asset: $0.asset, projectDir: projectDir) }.map(\.id))
        var project = project
        MotionPieces.forgetOwnSizes(&project, projectDir: projectDir)
        var renderable = project
        renderable.audioMix = renderable.audioMix.map { measured($0, projectDir: projectDir) }
        let trackState = EditorTrackState.load(directory: projectDir)
        let hidden = trackState.hidden
        renderable.cutaways.removeAll { outside.contains($0.id) || excluding.contains($0.id) }
        for i in renderable.cutaways.indices where trackState.muted.contains(renderable.cutaways[i].lane) {
            renderable.cutaways[i].includeAudio = false
        }
        let off = renderable.cutaways.filter { hidden.contains($0.lane) || $0.hidden == true }
        renderable.cutaways.removeAll { hidden.contains($0.lane) || $0.hidden == true }
        var detailed = TimelineBuilder.buildDetailed(project: renderable, words: words, captions: cards, style: style.caption, hidden: off)
        if trackState.captionsHidden { detailed.timeline.captionsHidden = true }
        if trackState.pictureHidden { for i in detailed.timeline.segments.indices { detailed.timeline.segments[i].hidden = true } }
        detailed.timeline.luts = LUTFiles.load(renderable.allLUTs, in: projectDir)
        var sectionEnd = 0
        for section in detailed.timeline.compositionSections {
            guard section.startMs >= sectionEnd,
                  section.isValid(durationMs: Int((detailed.timeline.duration * 1000).rounded())) else {
                throw .user("Invalid or overlapping composition section at \(section.startMs) ms.")
            }
            sectionEnd = section.endMs
        }
        detailed.droppedCutaways += project.cutaways.filter { outside.contains($0.id) }.map {
            DroppedCutaway(id: $0.id, reason: .missingAsset, note: "cutaway \($0.id): asset outside the project")
        }
        var sources: [String: URL] = [:]
        for s in project.sources { sources[s.id] = projectDir.appendingPathComponent(s.path) }
        var cutawayAssets: [String: URL] = [:]
        for c in detailed.editing.cutaways { cutawayAssets[c.id] = projectDir.appendingPathComponent(c.asset) }
        var inputs = RenderInputs(project: project, words: words, cards: cards, style: style.caption, audio: style.audio,
                                  detailed: detailed, sources: sources,
                                  captionPlacement: SafeArea.captionPlacement(style: style.caption.drawn(on: project.format), zones: zones),
                                  cutawayAssets: cutawayAssets, projectDir: projectDir, trackSignature: trackState.renderSignature, zones: zones)
        for seam in Set(detailed.timeline.cutaways.compactMap { $0.split?.seam }) {
            var moved = style.caption.drawn(on: project.format)
            moved.centerY = seam
            inputs.seamPlacements[seam] = SafeArea.captionPlacement(style: moved, zones: zones)
        }
        inputs.placePivots()
        inputs.resolveMotionAssets(projectDir: projectDir, templates: motionTemplates)
        return inputs
    }

    /// Graphics turn about what is on their page: a text card about its text, others about the room they are laid out in.
    mutating func placePivots() {
        func place(_ all: inout [RenderTimeline.Cutaway], _ inputs: RenderInputs) {
            for i in all.indices where all[i].kind == "motion" {
                guard let cutaway = inputs.project.cutaways.first(where: { $0.id == all[i].id }), cutaway.ownSize == nil else { continue }
                let safe = TextCard.safeBox(cutaway, inputs)
                all[i].pivot?.x = safe.x + safe.width / 2
                all[i].pivot?.y = safe.y + safe.height / 2
                if TextCard.isCard(cutaway) {
                    let middle = TextCard.middle(cutaway, inputs: inputs)
                    all[i].pivot?.x = middle.x
                    all[i].pivot?.y = middle.y
                }
            }
        }
        let inputs = self
        place(&detailed.timeline.cutaways, inputs)
        place(&detailed.hiddenCutaways, inputs)
    }

    /// Points each motion cutaway at the cached file for its current hash when that file exists.
    /// A piece that does not resolve keeps its recorded asset.
    mutating func resolveMotionAssets(projectDir: URL, templates: URL?) {
        for c in timeline.cutaways where c.kind == "motion" {
            guard let cutaway = project.cutaways.first(where: { $0.id == c.id }),
                  let piece = try? MotionPieces.resolve(cutaway, inputs: self, projectDir: projectDir,
                                                        templates: templates, backend: MotionRenderers.defaultBackend)
            else { continue }
            let url = projectDir.appendingPathComponent(piece.asset)
            if FileManager.default.fileExists(atPath: url.path) { cutawayAssets[c.id] = url }
        }
    }

    /// True for an existing asset that resolves (symlinks, `..`) outside the project. Missing files are left to the
    /// render's "asset missing" note.
    static func isOutside(asset: String?, projectDir: URL) -> Bool {
        guard let asset, !asset.isEmpty else { return false }
        let url = projectDir.appendingPathComponent(asset).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let root = projectDir.standardizedFileURL.resolvingSymlinksInPath().path
        return !url.resolvingSymlinksInPath().path.hasPrefix(root + "/")
    }
}

/// Style and safe box of one caption.
struct CaptionPlace: Sendable, Equatable {
    var style: CaptionStyle
    var placement: LayerPlacement
}
