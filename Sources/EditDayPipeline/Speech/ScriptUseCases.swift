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
        let project = try wrapStore { () throws(StoreError) in try store.load() }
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
        let result = try Self.relink(plan.link, project: project, store: store, projectDir: projectDir, paths: paths, command: "script-match")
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

    /// Re-runs correction against `link`, rewrites words.json (dropping the stale captions.json) and records
    /// link + transcript in one mutation.
    static func relink(
        _ link: ScriptLink, project: Project, store: ProjectStore, projectDir: URL, paths: EditDayPaths, command: String
    ) throws(PipelineError) -> RelinkResult {
        var rebuilt: TranscriptFiles.Rebuilt?
        var rawEngine: String?
        if let raw = try? TranscriptFiles.loadRaw(projectDir: projectDir, project: project) {
            let r = TranscriptFiles.rebuild(
                raw: raw, scriptPath: link.path, corrections: project.transcript?.corrections ?? [],
                previousEngine: project.transcript?.engine, projectDir: projectDir, paths: paths)
            try TranscriptFiles.writeWords(r.transcript, applied: r.applied, projectDir: projectDir)
            rebuilt = r
            rawEngine = raw.engine
        }
        let updated = try wrapStore { () throws(StoreError) in
            try store.mutate(command: command) { p in
                p.script = link
                if let rawEngine, let rebuilt {
                    var t = p.transcript ?? Transcript(engine: rawEngine, file: TranscriptFiles.wordsFile)
                    t.engine = rawEngine
                    t.file = TranscriptFiles.wordsFile
                    t.corrections = rebuilt.corrections
                    p.transcript = t
                }
                return "script \(link.path)"
            }
        }
        return RelinkResult(
            changes: rebuilt?.scriptChanges ?? [], orphaned: rebuilt?.orphanedCorrections ?? 0,
            skipped: rebuilt?.correctionSkipped, version: updated.version)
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
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let dest = projectDir.appendingPathComponent(TranscriptFiles.scriptFile)
        if file.standardizedFileURL.path != dest.standardizedFileURL.path {
            try ScriptMatching.perform(copy: (file, dest))
        }
        let score = (try? TranscriptFiles.loadCurrent(projectDir: projectDir)).map {
            ScriptMatcher.score(transcript: TranscriptFiles.tokens($0), script: parsed)
        }
        let link = ScriptLink(path: TranscriptFiles.scriptFile, origin: file.standardizedFileURL.path, score: score)
        let result = try ScriptMatch.relink(link, project: project, store: store, projectDir: projectDir, paths: paths, command: "script-set")
        let ref = ScriptRef(name: file.lastPathComponent, score: score)
        return ScriptMatchSummary(
            scores: score == nil ? [] : [ref], threshold: config.scriptMatchThreshold, linked: ref, path: link.path,
            corrections: result.changes.count, examples: TranscriptFiles.examples(result.changes),
            orphanedCorrections: result.orphaned, correctionSkipped: result.skipped, version: result.version)
    }
}
