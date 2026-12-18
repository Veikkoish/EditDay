import EditDayCore
import Foundation

public struct ScriptMatchSummary: Codable, Sendable, Equatable {
    public var scores: [ScriptRef]
    public var threshold: Double
    public var linked: ScriptRef?
    public var path: String?
    public var corrections: Int
    public var examples: [String]
    /// Manual corrections kept in project.json but not applied (their word could not be found).
    public var orphanedCorrections: Int = 0
    /// Why script correction was skipped (e.g. "transcript too long").
    public var correctionSkipped: String?
    public var version: Int

    public var humanLines: [String] {
        var lines = scores.isEmpty ? ["no candidate scripts"] : scores.map { "  \($0.name)  \(Format.number($0.score ?? 0, 3))" }
        if let linked {
            lines.insert("script candidates (threshold \(Format.number(threshold, 2))):", at: 0)
            lines.append("linked \(linked.name) (score \(Format.number(linked.score ?? 0, 3))) as \(path ?? "script.md")")
            var corr = "corrections: \(corrections)"
            if !examples.isEmpty { corr += "  " + examples.joined(separator: ", ") }
            lines.append(corr)
            if let correctionSkipped { lines.append("correction skipped: \(correctionSkipped)") }
            if orphanedCorrections > 0 { lines.append("\(orphanedCorrections) corrections orphaned (kept in project.json, not applied)") }
        } else {
            lines.insert("script candidates (threshold \(Format.number(threshold, 2))):", at: 0)
            lines.append("no script matched; nothing linked")
        }
        return lines
    }
}

public struct ScriptMatch: Sendable {
    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    public func run(projectDir: URL) throws(PipelineError) -> ScriptMatchSummary {
        let store = ProjectStore(directory: projectDir)
        // The base the final write is checked against (strict, ADR 0018/0021): read before the long job.
        let base = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
        let project = base.project
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let current = try TranscriptFiles.loadCurrent(projectDir: projectDir)
        let ranked = ScriptMatching.rank(
            tokens: TranscriptFiles.tokens(current), projectDir: projectDir, scriptsDir: config.scriptsURL(paths: paths))
        let top = ranked.prefix(3).map { ScriptRef(name: $0.name, score: $0.score) }
        guard let best = ranked.first, best.score >= config.scriptMatchThreshold else {
            return ScriptMatchSummary(
                scores: top, threshold: config.scriptMatchThreshold, linked: nil, path: nil, corrections: 0, examples: [],
                version: project.version)
        }
        let plan = ScriptMatching.plan(best: best, project: project, projectDir: projectDir)
        try ScriptMatching.perform(copy: plan.copy)
        let result = try Self.relink(plan.link, base: base, store: store, projectDir: projectDir, paths: paths, command: "script-match")
        return ScriptMatchSummary(
            scores: top, threshold: config.scriptMatchThreshold, linked: ScriptRef(name: best.name, score: best.score),
            path: plan.link.path, corrections: result.changes.count, examples: TranscriptFiles.examples(result.changes),
            orphanedCorrections: result.orphaned, correctionSkipped: result.skipped, version: result.version)
    }

    struct RelinkResult {
        var changes: [TranscriptCorrector.Change]
        var orphaned: Int
        var skipped: String?
        var version: Int
    }

    /// Re-runs correction against `link` on `base` (the project read at command start), then, in one hold of the
    /// project lock, checks that `project.json` is still exactly `base` (version + digest), rewrites words.json +
    /// its marker (dropping the stale captions.json) and saves link + transcript as one version.
    /// If anything wrote the project meanwhile (e.g. a word-text edit in the app during the long correction), it
    /// throws `ProjectSession.staleEdit` and writes nothing: the user reruns. Never merges, never overwrites.
    static func relink(
        _ link: ScriptLink, base: ProjectSnapshot, store: ProjectStore, projectDir: URL, paths: EditDayPaths, command: String
    ) throws(PipelineError) -> RelinkResult {
        let project = base.project
        var rebuilt: TranscriptFiles.Rebuilt?
        var rawEngine: String?
        if let raw = try? TranscriptFiles.loadRaw(projectDir: projectDir, project: project) {
            rebuilt = TranscriptFiles.rebuild(
                raw: raw, scriptPath: link.path, corrections: project.transcript?.corrections ?? [],
                previousEngine: project.transcript?.engine, projectDir: projectDir, paths: paths)
            rawEngine = raw.engine
        }
        var updated = project
        updated.script = link
        if let rawEngine, let rebuilt {
            var t = updated.transcript ?? Transcript(engine: rawEngine, file: TranscriptFiles.wordsFile)
            t.engine = rawEngine
            t.file = TranscriptFiles.wordsFile
            t.corrections = rebuilt.corrections
            updated.transcript = t
        }
        let held = try wrapStore { () throws(StoreError) in try store.acquireExclusive() }
        defer { held.release() }
        let onDisk = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
        guard EditBase(onDisk) == EditBase(base) else { throw ProjectSession.staleEdit }
        if let rebuilt {
            try TranscriptFiles.writeWordsLocked(rebuilt.transcript, applied: rebuilt.applied, projectDir: projectDir)
        }
        let saved: ProjectSnapshot
        do throws(StoreError) {
            saved = try store.save(updated, expectedVersion: base.version, expectedDigest: base.digest,
                                   command: command, summary: "script \(link.path)", holding: held)
        } catch {
            switch error {
            case .conflict, .modifiedExternally: throw ProjectSession.staleEdit
            default: throw .store(error)
            }
        }
        return RelinkResult(
            changes: rebuilt?.scriptChanges ?? [], orphaned: rebuilt?.orphanedCorrections ?? 0,
            skipped: rebuilt?.correctionSkipped, version: saved.version)
    }
}

public struct ScriptSet: Sendable {
    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    public func run(file: URL, projectDir: URL) throws(PipelineError) -> ScriptMatchSummary {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw .user("cannot read script \(file.path)") }
        let parsed = ScriptParser.parse(text)
        guard !parsed.tokens.isEmpty else { throw .user("script \(file.lastPathComponent) has no spoken text") }
        let store = ProjectStore(directory: projectDir)
        let base = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let dest = projectDir.appendingPathComponent(TranscriptFiles.scriptFile)
        if file.standardizedFileURL.path != dest.standardizedFileURL.path {
            try ScriptMatching.perform(copy: (file, dest))
        }
        let score = (try? TranscriptFiles.loadCurrent(projectDir: projectDir)).map {
            ScriptMatcher.score(transcript: TranscriptFiles.tokens($0), script: parsed)
        }
        let link = ScriptLink(path: TranscriptFiles.scriptFile, origin: file.standardizedFileURL.path, score: score)
        let result = try ScriptMatch.relink(link, base: base, store: store, projectDir: projectDir, paths: paths, command: "script-set")
        let ref = ScriptRef(name: file.lastPathComponent, score: score)
        return ScriptMatchSummary(
            scores: score == nil ? [] : [ref], threshold: config.scriptMatchThreshold, linked: ref, path: link.path,
            corrections: result.changes.count, examples: TranscriptFiles.examples(result.changes),
            orphanedCorrections: result.orphaned, correctionSkipped: result.skipped, version: result.version)
    }
}
