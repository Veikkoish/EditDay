import EditDayCore
import EditDayGraphics
import Foundation

/// Keeps `derived/words.json` in step with `project.json`'s `transcript.corrections` (ADR 0018).
///
/// `project.json` is the truth. `derived/words.manual.json` (the marker) lists the corrections baked into
/// `words.json`; `reconcile` diffs it against the project and rewrites only the `.text` of the words involved.
/// It never re-times or drops a word, needs no raw transcript or script, and is idempotent: a crash anywhere
/// heals on the next call. A missing marker (legacy project) means "every current correction is applied".
///
/// Card boundaries freeze on a text edit: if `captions.json` was fresh it is rewritten unchanged (so it stays
/// newer than `words.json`); if it was absent or stale, the cards grouped from the pre-edit words are written.
/// A text edit therefore never moves a caption card's start or end.
public enum ManualTextSync {
    public static let markerFile = "derived/words.manual.json"

    /// Reconciles under the project lock against `project.json` as read **inside** the lock, so a writer that
    /// landed after the caller's own read (an app edit racing `eday undo`) is never reverted in `words.json`.
    /// Returns true when files were written. Blocks: call off the pool.
    @discardableResult
    public static func reconcile(projectDir: URL) throws(PipelineError) -> Bool {
        let store = ProjectStore(directory: projectDir)
        let held = try wrapStore { () throws(StoreError) in try store.acquireExclusive() }
        defer { held.release() }
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        return try reconcileLocked(projectDir: projectDir, project: project)
    }

    /// Caller holds the project lock and passes `project.json` as read under it.
    static func reconcileLocked(projectDir: URL, project: Project) throws(PipelineError) -> Bool {
        let wordsURL = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        guard FileManager.default.fileExists(atPath: wordsURL.path) else { return false }
        let current = try TranscriptFiles.read(WordTranscript.self, wordsURL)
        let corrections = project.transcript?.corrections ?? []
        let marker = readMarker(projectDir: projectDir)
        let applied = marker ?? ManualCorrections.assumedApplied(current, corrections: corrections)
        let result = ManualCorrections.reconcile(current, applied: applied, corrections: corrections)
        guard result.changed else { return false }
        if result.transcript != current {
            let cards = try frozenCards(projectDir: projectDir, project: project, words: current)
            try writeWords(result.transcript, applied: result.applied, previous: applied, projectDir: projectDir)
            try writeCards(cards, projectDir: projectDir)
        } else if marker != result.applied {
            try writeMarker(result.applied, projectDir: projectDir)
        }
        return true
    }

    /// Crash-safe replacement of `words.json` + marker (caller holds the project lock). Each file is replaced
    /// atomically, but not both together, so the order matters:
    /// 1. marker = `previous + applied` (intent). `ManualCorrections.reconcile` reverts an entry only where its word
    ///    still shows the entry's `text`, newest entry first, so this one marker reverts correctly whichever
    ///    `words.json` (old or new) a crash leaves behind.
    /// 2. `words.json`.
    /// 3. marker = `applied`.
    /// Writing words first (a crash leaves the old marker: a new correction is never reverted, so undo keeps the
    /// wrong word) or the new marker first (a removed correction is never reverted) would each lose a case.
    static func writeWords(_ words: WordTranscript, applied: [AppliedCorrection], previous: [AppliedCorrection]?,
                           projectDir: URL) throws(PipelineError) {
        if let previous, previous != applied {
            try writeMarker(previous + applied, projectDir: projectDir)
        }
        try TranscriptFiles.write(words, to: projectDir.appendingPathComponent(TranscriptFiles.wordsFile))
        try writeMarker(applied, projectDir: projectDir)
    }

    /// The marker, or nil when it is missing or unreadable (then treated as legacy).
    static func readMarker(projectDir: URL) -> [AppliedCorrection]? {
        let url = projectDir.appendingPathComponent(markerFile)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([AppliedCorrection].self, from: data)
    }

    static func writeMarker(_ applied: [AppliedCorrection], projectDir: URL) throws(PipelineError) {
        try TranscriptFiles.write(applied, to: projectDir.appendingPathComponent(markerFile))
    }

    /// The cards in effect before the edit: fresh `captions.json`, else the style's grouping of `words`.
    static func frozenCards(projectDir: URL, project: Project, words: WordTranscript) throws(PipelineError) -> [CaptionCard] {
        let capURL = projectDir.appendingPathComponent(TranscriptFiles.captionsFile)
        if isFresh(projectDir: projectDir) { return try TranscriptFiles.read([CaptionCard].self, capURL) }
        let style: CaptionStyle
        do { style = try StyleLoader.load(name: project.style).caption } catch { throw .graphics(error) }
        return CaptionGrouper.group(words.words, options: CaptionOptions(style: style, language: words.spoken))
    }

    /// Same rule as `RenderInputs`: `captions.json` exists and is strictly newer than `words.json`.
    static func isFresh(projectDir: URL) -> Bool {
        let capURL = projectDir.appendingPathComponent(TranscriptFiles.captionsFile)
        let wordsURL = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        return FileManager.default.fileExists(atPath: capURL.path)
            && (TranscriptFiles.mtime(capURL) ?? .distantPast) > (TranscriptFiles.mtime(wordsURL) ?? .distantFuture)
    }

    /// Writes `cards` after `words.json` and makes sure the file reads as fresh (mtime strictly newer).
    static func writeCards(_ cards: [CaptionCard], projectDir: URL) throws(PipelineError) {
        let capURL = projectDir.appendingPathComponent(TranscriptFiles.captionsFile)
        try TranscriptFiles.write(cards, to: capURL)
        let wordsTime = TranscriptFiles.mtime(projectDir.appendingPathComponent(TranscriptFiles.wordsFile)) ?? .distantPast
        if (TranscriptFiles.mtime(capURL) ?? .distantPast) <= wordsTime {
            try? FileManager.default.setAttributes([.modificationDate: wordsTime.addingTimeInterval(0.01)],
                                                   ofItemAtPath: capURL.path)
        }
    }
}
