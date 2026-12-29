import EditDayCore
import Foundation

/// One transcript word for the transcript view.
public struct TranscriptWord: Sendable, Equatable, Identifiable {
    public var id: Int { index }
    /// Index into `derived/words.json` (pass ranges of these to `ProjectSession.removeWords/restoreWords(_:wordsDigest:)`).
    public var index: Int
    public var text: String
    public var sourceStart: Double
    public var sourceEnd: Double
    /// The word's midpoint is in a kept range.
    public var kept: Bool
    /// Output (edited timeline) times; nil when removed.
    public var outputStart: Double?
    public var outputEnd: Double?
}

/// One caption card as it appears in the edited output.
public struct CaptionItem: Sendable, Equatable, Identifiable {
    /// Position in `SessionContent.captions` (output order).
    public var id: Int
    /// Grouped-card index (pass to `ProjectSession.setCaptionText(card:text:wordsDigest:start:end:)`).
    public var card: Int
    /// The text shown (override or generated).
    public var text: String
    /// The generated card text before any override.
    public var originalText: String
    public var overridden: Bool
    /// The text drawn when a translation is shown; nil when that is `text`.
    public var translation: String?
    /// This text began with an earlier caption.
    public var continues = false
    /// The text drawn.
    public var shownText: String { translation ?? text }
    public var outputStart: Double
    public var outputEnd: Double
}

/// A generated caption whose text was emptied, so it does not show. `setCaptionText(card:text: nil…)` brings it back.
public struct HiddenCaption: Sendable, Equatable, Identifiable {
    public var id: String { manualID ?? "card-\(card)" }
    /// Grouped-card index; -1 for one the user made.
    public var card: Int
    /// Set for a caption the user made, which is hidden in the project instead.
    public var manualID: String?
    /// The generated text it would show.
    public var text: String
    public var outputStart: Double
    public var outputEnd: Double
}

/// Derived view of one project version: render inputs plus per-word and per-card output times.
public struct SessionContent: Sendable, Equatable {
    public var inputs: RenderInputs
    /// FNV-1a digest of `derived/words.json` (nil without a transcript).
    public var wordsDigest: String?
    /// The speech source the words belong to.
    public var sourceId: String
    public var transcript: [TranscriptWord]
    public var captions: [CaptionItem]
    /// Empty while the caption row is off.
    public var shownCaptions: [CaptionItem] { timeline.captionsHidden == true ? [] : captions }
    /// In output order; without those whose words are cut.
    public var hiddenCaptions: [HiddenCaption] = []
    /// Gain an export applies: from the sound the last final render measured (`derived/render.json`) and the loudness chosen
    /// now. 0 if there was none.
    public var renderGainDB: Double

    public var timeline: RenderTimeline { inputs.timeline }
    /// `timeline` with hidden overlays in their places: for edits, collisions and what the inspector works on, never for drawing.
    public var editing: RenderTimeline { inputs.detailed.editing }
    public var map: TimelineMap { inputs.detailed.map }
    public var duration: Double { inputs.timeline.duration }

    /// What shows behind the speaker between two output times (ms).
    public func background(_ range: Range<Int>) -> PictureBackground {
        .of(range, in: timeline.compositionSections, cutoutLayout: inputs.project.layout == .cutout)
    }

    /// Index of the word spoken at output time `t` (for highlighting while playing).
    public func wordIndex(atOutput t: Double) -> Int? {
        guard let words = inputs.words?.words else { return nil }
        return map.wordIndex(atOutput: t, in: words, sourceId: sourceId)
    }

    /// Blocking file reads: call off the cooperative pool.
    public static func load(project: Project, projectDir: URL) throws(PipelineError) -> SessionContent {
        let inputs = try RenderInputs.load(project: project, projectDir: projectDir)
        let wordsURL = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        let digest = (try? Data(contentsOf: wordsURL)).map(ProjectSnapshot.digest(of:))
        let sourceId = inputs.words?.source
            ?? (project.sources.first { $0.role == .talent } ?? project.sources.first)?.id
            ?? TimelineBuilder.effectiveCuts(project).first?.source ?? ""
        let map = inputs.detailed.map
        let transcript = (inputs.words?.words ?? []).enumerated().map { i, w -> TranscriptWord in
            var item = TranscriptWord(index: i, text: w.text, sourceStart: w.start, sourceEnd: w.end, kept: false)
            if let e = map.entryIndex(forSource: w.source ?? sourceId, time: (w.start + w.end) / 2) {
                let entry = map.entries[e]
                item.kept = true
                item.outputStart = entry.output(atSource: w.start)
                item.outputEnd = entry.output(atSource: w.end)
            }
            return item
        }
        let cards = inputs.detailed.cards
        let overrides = CaptionOverrides.resolve(project.captions.overrides, cards: cards)
        let generated = overrides.isEmpty ? [:] : generatedTexts(inputs: inputs)
        var captions = zip(inputs.timeline.captions, inputs.detailed.captionCards).enumerated().map { i, pair in
            let (caption, card) = pair
            return CaptionItem(id: i, card: card, text: SubtitleImport.unwrapped(caption.text),
                               originalText: overrides[card] != nil
                                   ? generated[card]?.text ?? (cards.indices.contains(card) ? cards[card].text : caption.text)
                                   : SubtitleImport.unwrapped(caption.text),
                               overridden: overrides[card] != nil, outputStart: caption.start, outputEnd: caption.end)
        }
        for (i, shown) in (inputs.timeline.translated ?? []).enumerated() where shown.continues != nil && captions.indices.contains(i) {
            captions[i].translation = SubtitleImport.unwrapped(shown.text)
            captions[i].continues = shown.continues == true
        }
        let imported = SubtitleImport.hasImported(project)
        let hidden = (imported ? [:] : overrides).compactMap { card, text in
            text.isEmpty ? generated[card].map { HiddenCaption(card: card, text: $0.text, outputStart: $0.start, outputEnd: $0.end) } : nil
        } + project.captions.manual.filter { $0.hidden == true && (!imported || SubtitleImport.isImported($0)) }.map {
            HiddenCaption(card: -1, manualID: $0.id, text: $0.text, outputStart: $0.start, outputEnd: $0.end)
        }
        let hiddenInOrder = hidden.sorted { $0.outputStart < $1.outputStart }
        let record = try? TranscriptFiles.read(RenderRecord.self, projectDir.appendingPathComponent(RenderProject.recordFile))
        // Not the recorded gain: that export may have had another target.
        let gain = record.map { $0.report.loudnessIn.map(inputs.audio.gainDB) ?? $0.report.gainDB } ?? 0
        return SessionContent(inputs: inputs, wordsDigest: digest, sourceId: sourceId, transcript: transcript,
                              captions: captions, hiddenCaptions: hiddenInOrder, renderGainDB: gain)
    }

    /// The text each card shows without overrides and when it first shows, from the current word texts (a frozen captions.json keeps the
    /// text from before a word edit).
    static func generatedTexts(inputs: RenderInputs) -> [Int: (text: String, start: Double, end: Double)] {
        guard let words = inputs.words else { return [:] }
        var plain = inputs.project
        plain.captions.overrides = []
        plain.cutaways = []
        let built = TimelineBuilder.buildDetailed(project: plain, words: words, captions: inputs.cards, style: inputs.style)
        var out: [Int: (text: String, start: Double, end: Double)] = [:]
        for (caption, card) in zip(built.timeline.captions, built.captionCards) {
            out[card] = out[card].map { ($0.text + " " + caption.text, $0.start, caption.end) } ?? (caption.text, caption.start, caption.end)
        }
        return out
    }
}

/// What the session emits. Read `ProjectSession.content` / `.historyState` after a change for derived data.
public enum SessionEvent: Sendable {
    /// `project.json` changed (any writer, including this session). `activity` holds the log entries with
    /// versions in `(old.version, new.version]` that were already written (the line can land slightly after the
    /// file; it then arrives via `.activityAppended`).
    case projectChanged(old: ProjectSnapshot, new: ProjectSnapshot, activity: [ProjectStore.Activity])
    /// New lines in `derived/activity.jsonl` (every line exactly once; use this to build the feed).
    case activityAppended([ProjectStore.Activity])
    /// Derived files (words/captions/render record) changed without a project change; `content` was rebuilt.
    case contentChanged
    /// Reloading failed (e.g. a hand edit left invalid JSON); the session keeps the last good state.
    case reloadFailed(PipelineError)
}
