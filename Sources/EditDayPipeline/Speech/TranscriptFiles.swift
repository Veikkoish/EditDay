import EditDayCore
import Foundation

/// File layout and shared transcript plumbing for the speech use cases.
enum TranscriptFiles {
    static let wordsFile = "derived/words.json"
    static let captionsFile = "derived/captions.json"
    static let scriptFile = "script.md"

    static func rawFile(_ engine: String) -> String { "derived/words.\(engine).json" }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }

    static func read<T: Decodable>(_ type: T.Type, _ url: URL) throws(PipelineError) -> T {
        // The usual reason, and the only one with a next step.
        if url.lastPathComponent == "words.json", !FileManager.default.fileExists(atPath: url.path) {
            throw .user("no transcript (\(wordsFile)); run eday transcribe first")
        }
        do {
            return try JSONDecoder().decode(T.self, from: try Data(contentsOf: url))
        } catch {
            let next = url.lastPathComponent == "words.json" ? " Run eday transcribe to make it again." : ""
            throw .user("cannot read \(url.path): \(error.localizedDescription)\(next)")
        }
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws(PipelineError) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder().encode(value).write(to: url, options: .atomic)
        } catch {
            throw .user("cannot write \(url.path): \(error.localizedDescription)")
        }
    }

    /// `derived/words.<engine>.json` files, newest first (not `words.json`, the corrections in
    /// `ManualTextSync.markerFile`, or damaged files set aside by `TranscriptRepair`).
    static func rawFiles(projectDir: URL) -> [URL] {
        let dir = projectDir.appendingPathComponent("derived", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let raws = urls.filter {
            let n = $0.lastPathComponent
            return n.hasPrefix("words.") && n.hasSuffix(".json") && n != "words.json"
                && n != "words.manual.json" && !n.hasPrefix("words.damaged")
        }
        func mtime(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return raws.sorted { (mtime($0), $1.lastPathComponent) > (mtime($1), $0.lastPathComponent) }
    }

    /// The raw engine transcript the current `words.json` derives from.
    static func loadRaw(projectDir: URL, project: Project) throws(PipelineError) -> WordTranscript {
        if let engine = project.transcript?.engine {
            let url = projectDir.appendingPathComponent(rawFile(engine))
            if FileManager.default.fileExists(atPath: url.path) { return try read(WordTranscript.self, url) }
        }
        if let newest = rawFiles(projectDir: projectDir).first { return try read(WordTranscript.self, newest) }
        let current = projectDir.appendingPathComponent(wordsFile)
        if FileManager.default.fileExists(atPath: current.path) { return try read(WordTranscript.self, current) }
        throw .user("no transcript; run eday transcribe")
    }

    /// `derived/words.json` if present, else the newest raw file.
    static func loadCurrent(projectDir: URL) throws(PipelineError) -> WordTranscript {
        let current = projectDir.appendingPathComponent(wordsFile)
        if FileManager.default.fileExists(atPath: current.path) { return try read(WordTranscript.self, current) }
        if let newest = rawFiles(projectDir: projectDir).first { return try read(WordTranscript.self, newest) }
        throw .user("no transcript; run eday transcribe")
    }

    static func tokens(_ t: WordTranscript) -> [String] {
        t.words.flatMap { TextNormalizer.tokens($0.text) }
    }

    static func parseScript(projectDir: URL, path: String, language: SpeechLanguage = .english) -> ParsedScript? {
        guard let text = try? String(contentsOf: projectDir.appendingPathComponent(path), encoding: .utf8) else { return nil }
        return ScriptParser.parse(text, language: language)
    }

    static func vocabulary(projectDir: URL, paths: EditDayPaths, script: ParsedScript?) -> Vocabulary {
        VocabularyBuilder.build(
            script: script, projectVocab: projectDir.appendingPathComponent("vocab.txt"), globalVocab: paths.vocabFile)
    }

    struct Rebuilt {
        var transcript: WordTranscript
        var scriptChanges: [TranscriptCorrector.Change]
        /// Every manual correction (never dropped), re-anchored to the new transcript.
        var corrections: [Transcript.Correction]
        var appliedCorrections: Int
        var orphanedCorrections: Int
        /// The corrections baked into `transcript` (the `words.manual.json` marker).
        var applied: [AppliedCorrection] = []
        /// Why script correction did not run (e.g. transcript too long), if it was attempted.
        var correctionSkipped: String?
    }

    /// raw -> script correction (if linked) -> manual corrections (anchored by time/text, see
    /// `ManualCorrections`). `previousEngine` is the project transcript's engine before this rebuild. Does not write.
    static func rebuild(
        raw: WordTranscript, scriptPath: String?, corrections: [Transcript.Correction], previousEngine: String?,
        projectDir: URL, paths: EditDayPaths, scriptFile: URL? = nil
    ) -> Rebuilt {
        var current = raw
        var changes: [TranscriptCorrector.Change] = []
        var skipped: String?
        // `scriptFile`: read the script from there (a staged copy) instead of `<projectDir>/<scriptPath>`.
        let parsedScript = scriptFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map { ScriptParser.parse($0, language: raw.spoken) }
            ?? scriptPath.flatMap { parseScript(projectDir: projectDir, path: $0, language: raw.spoken) }
        if scriptPath != nil, let parsed = parsedScript {
            let vocab = vocabulary(projectDir: projectDir, paths: paths, script: parsed)
            let result = TranscriptCorrector.correct(raw, script: parsed, vocabulary: vocab)
            current = result.transcript
            changes = result.changes
            skipped = result.skippedReason
        }
        let manual = ManualCorrections.apply(corrections, to: current, previousEngine: previousEngine)
        return Rebuilt(
            transcript: manual.transcript, scriptChanges: changes, corrections: manual.corrections,
            appliedCorrections: manual.applied, orphanedCorrections: manual.orphaned, applied: manual.appliedList,
            correctionSkipped: skipped)
    }

    /// Writes `derived/words.json` + its manual-text marker (`applied`: the corrections baked in, see
    /// `ManualTextSync`) under the project lock, and removes `derived/captions.json`, whose word indices/texts
    /// are now stale (`eday captions` regenerates it).
    static func writeWords(_ transcript: WordTranscript, applied: [AppliedCorrection],
                           projectDir: URL) throws(PipelineError) {
        let store = ProjectStore(directory: projectDir)
        let held = try wrapStore { () throws(StoreError) in try store.acquireExclusive() }
        defer { held.release() }
        try writeWordsLocked(transcript, applied: applied, projectDir: projectDir)
    }

    /// The caller holds the project lock, including during store.mutate.
    static func writeWordsLocked(_ transcript: WordTranscript, applied: [AppliedCorrection],
                                 projectDir: URL) throws(PipelineError) {
        // Crash-safe order (see `ManualTextSync.writeWords`). With no marker there is nothing to merge: a crash before
        // the marker is written leaves none, which reads as legacy (`assumedApplied`).
        let previous: [AppliedCorrection]? = FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(wordsFile).path)
            ? ManualTextSync.readMarker(projectDir: projectDir) : nil
        try ManualTextSync.writeWords(transcript, applied: applied, previous: previous, projectDir: projectDir)
        try? FileManager.default.removeItem(at: projectDir.appendingPathComponent(captionsFile))
    }

    /// Writes `transcript` to a temp file next to `words.json` without touching `words.json`, marker or captions.
    /// Pair with `commitStagedWordsLocked`; the caller removes the temp if it never commits.
    static func stageWords(_ transcript: WordTranscript, projectDir: URL) throws(PipelineError) -> URL {
        let words = projectDir.appendingPathComponent(wordsFile)
        let url = words.deletingLastPathComponent().appendingPathComponent(".\(words.lastPathComponent).\(UUID().uuidString).tmp")
        try write(transcript, to: url)
        return url
    }

    /// Moves a staged words file into place with the same marker order as `ManualTextSync.writeWords` (merged
    /// marker, words, final marker), then drops the stale captions.json. The caller holds the project lock.
    static func commitStagedWordsLocked(_ staged: URL, applied: [AppliedCorrection], projectDir: URL) throws(PipelineError) {
        let words = projectDir.appendingPathComponent(wordsFile)
        let previous: [AppliedCorrection]? = FileManager.default.fileExists(atPath: words.path)
            ? ManualTextSync.readMarker(projectDir: projectDir) : nil
        if let previous, previous != applied {
            try ManualTextSync.writeMarker(previous + applied, projectDir: projectDir)
        }
        try moveIntoPlace(staged, to: words)
        try ManualTextSync.writeMarker(applied, projectDir: projectDir)
        try? FileManager.default.removeItem(at: projectDir.appendingPathComponent(captionsFile))
    }

    /// Atomically replaces `dest` with `staged` (a plain move when `dest` does not exist).
    static func moveIntoPlace(_ staged: URL, to dest: URL) throws(PipelineError) {
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: staged)
            } else {
                try FileManager.default.moveItem(at: staged, to: dest)
            }
        } catch {
            throw .user("cannot write \(dest.path): \(error.localizedDescription)")
        }
    }

    static func mtime(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    static func examples(_ changes: [TranscriptCorrector.Change], limit: Int = 5) -> [String] {
        changes.prefix(limit).map { "\($0.from)→\($0.to)" }
    }
}

struct ScriptCandidate {
    var url: URL
    var name: String
    var parsed: ParsedScript
    var score: Double
    var isProjectScript: Bool
}

enum ScriptMatching {
    /// Project `script.md` first, then every readable non-empty `*.md` in the scripts dir (non-recursive, by name).
    static func rank(tokens: [String], projectDir: URL, scriptsDir: URL) -> [ScriptCandidate] {
        var out: [ScriptCandidate] = []
        func add(_ url: URL, isProject: Bool) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            let parsed = ScriptParser.parse(text)
            guard !parsed.tokens.isEmpty else { return }
            out.append(ScriptCandidate(
                url: url, name: url.lastPathComponent, parsed: parsed,
                score: ScriptMatcher.score(transcript: tokens, script: parsed), isProjectScript: isProject))
        }
        let own = projectDir.appendingPathComponent(TranscriptFiles.scriptFile)
        if FileManager.default.fileExists(atPath: own.path) { add(own, isProject: true) }
        let listing = (try? FileManager.default.contentsOfDirectory(at: scriptsDir, includingPropertiesForKeys: nil)) ?? []
        for url in listing.filter({ $0.pathExtension.lowercased() == "md" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            add(url, isProject: false)
        }
        // Stable: earlier candidates win ties.
        return out.enumerated().sorted { ($0.element.score, $1.offset) > ($1.element.score, $0.offset) }.map(\.element)
    }

    /// Link for `best`, plus the file copy needed (if any). Never overwrites an existing project script.
    static func plan(best: ScriptCandidate, project: Project, projectDir: URL) -> (link: ScriptLink, copy: (from: URL, to: URL)?) {
        if best.isProjectScript {
            return (ScriptLink(path: TranscriptFiles.scriptFile, origin: project.script?.origin ?? best.url.path, score: best.score), nil)
        }
        let hasOwn = FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(TranscriptFiles.scriptFile).path)
        let rel: String
        if hasOwn {
            let stem = ProjectResolver.slugify(best.url.deletingPathExtension().lastPathComponent) ?? "linked"
            rel = "script-\(stem).md"
        } else {
            rel = TranscriptFiles.scriptFile
        }
        return (ScriptLink(path: rel, origin: best.url.path, score: best.score), (best.url, projectDir.appendingPathComponent(rel)))
    }

    static func perform(copy: (from: URL, to: URL)?) throws(PipelineError) {
        guard let copy else { return }
        do {
            try? FileManager.default.removeItem(at: copy.to)
            try FileManager.default.copyItem(at: copy.from, to: copy.to)
        } catch {
            throw .user("cannot copy script to \(copy.to.path): \(error.localizedDescription)")
        }
    }
}

public struct ScriptRef: Codable, Sendable, Equatable {
    public var name: String
    public var score: Double?
}
