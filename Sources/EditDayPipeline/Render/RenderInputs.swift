import EditDayCore
import EditDayGraphics
import Foundation

/// Everything a render, preview or still frame needs, loaded from a project folder. Sendable.
///
/// Caption cards: `derived/captions.json` when it is newer than `derived/words.json`, else the style's grouping
/// of the words (same rule as `fb render`).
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
    /// Cutaway id (of `timeline.cutaways`) → absolute asset URL. The file is not checked for existence.
    public var cutawayAssets: [String: URL]

    public var timeline: RenderTimeline { detailed.timeline }

    public static func load(projectDir: URL) throws(PipelineError) -> RenderInputs {
        let store = ProjectStore(directory: projectDir)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        return try load(project: project, projectDir: projectDir)
    }

    /// Loads derived files and style for an already-loaded `project`.
    public static func load(project: Project, projectDir: URL) throws(PipelineError) -> RenderInputs {
        let style: (caption: CaptionStyle, audio: AudioTarget)
        do { style = try StyleLoader.load(name: project.style) } catch { throw .graphics(error) }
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
                : CaptionGrouper.group(words.words, options: CaptionOptions(style: s))
        }
        // Dropped before mapping, so an escaping cutaway cannot truncate a valid one.
        let outside = Set(project.cutaways.filter { isOutside(asset: $0.asset, projectDir: projectDir) }.map(\.id))
        var renderable = project
        renderable.cutaways.removeAll { outside.contains($0.id) }
        var detailed = TimelineBuilder.buildDetailed(project: renderable, words: words, captions: cards, style: style.caption)
        detailed.droppedCutaways += project.cutaways.filter { outside.contains($0.id) }.map {
            DroppedCutaway(id: $0.id, reason: .missingAsset, note: "cutaway \($0.id): asset outside the project")
        }
        var sources: [String: URL] = [:]
        for s in project.sources { sources[s.id] = projectDir.appendingPathComponent(s.path) }
        let platforms: [Platform]
        do { platforms = try PlatformLoader.loadAll() } catch { throw .user("cannot load platform safe zones: \(error)") }
        var cutawayAssets: [String: URL] = [:]
        for c in detailed.timeline.cutaways { cutawayAssets[c.id] = projectDir.appendingPathComponent(c.asset) }
        return RenderInputs(project: project, words: words, cards: cards, style: style.caption, audio: style.audio,
                            detailed: detailed, sources: sources,
                            captionPlacement: SafeArea.captionPlacement(style: style.caption, platforms: platforms),
                            cutawayAssets: cutawayAssets)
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
