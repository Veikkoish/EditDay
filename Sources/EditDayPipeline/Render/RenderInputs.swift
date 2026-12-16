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
        let detailed = TimelineBuilder.buildDetailed(project: project, words: words, captions: cards, style: style.caption)
        var sources: [String: URL] = [:]
        for s in project.sources { sources[s.id] = projectDir.appendingPathComponent(s.path) }
        return RenderInputs(project: project, words: words, cards: cards, style: style.caption, audio: style.audio,
                            detailed: detailed, sources: sources)
    }
}
