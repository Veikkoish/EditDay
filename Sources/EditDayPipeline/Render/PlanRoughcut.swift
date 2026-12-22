import EditDayCore
import EditDayMedia
import Foundation

public struct RoughcutSummary: Codable, Sendable, Equatable {
    public var source: String
    public var keptSeconds: Double
    public var removedSeconds: Double
    /// Removed seconds per reason (silence, retake, head, tail).
    public var removedByReason: [String: Double]
    public var cuts: Int
    public var retakes: Int
    /// Text of up to 3 dropped retake attempts.
    public var retakeTexts: [String]
    public var dryRun: Bool
    /// Project version after the mutation (nil on --dry-run).
    public var version: Int?
    /// The silence detector found nothing despite long word gaps; word timing decided the gap cuts.
    public var silenceDetectorUnreliable: Bool

    public var humanLines: [String] {
        let reasons = ["head", "silence", "retake", "tail"].compactMap { r in
            removedByReason[r].map { "\(r) \(Format.number($0, 1))" }
        }
        var lines = [
            "roughcut\(dryRun ? " (dry run)" : ""): kept \(Format.number(keptSeconds, 1)) s, removed "
                + "\(Format.number(removedSeconds, 1)) s" + (reasons.isEmpty ? "" : " (\(reasons.joined(separator: ", ")))")
                + ", \(cuts) cuts",
            "retakes dropped: \(retakes)",
        ]
        lines += retakeTexts.map { "  \"\($0)\"" }
        if silenceDetectorUnreliable {
            lines.append("warning: silence detector found no silences despite long word gaps; gaps cut by word timing")
        }
        if let version { lines.append("wrote cuts to project.json (v\(version))") }
        return lines
    }
}

/// Plans the rough cut from `derived/words.json` + silences and writes `cuts` (command "roughcut").
public struct PlanRoughcut: Sendable {
    public var paths: EditDayPaths
    public var extractAudio: AudioExtraction

    public init(paths: EditDayPaths, extractAudio: @escaping AudioExtraction = Transcribe.liveExtract) {
        self.paths = paths; self.extractAudio = extractAudio
    }

    public func run(dryRun: Bool = false, projectDir: URL,
                    initialProject: Project? = nil, wordsDigest: String? = nil, expected: EditBase? = nil) async throws(PipelineError) -> RoughcutSummary {
        let store = ProjectStore(directory: projectDir)
        let snapshot = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
        let project = snapshot.project
        if let expected, EditBase(snapshot) != expected { throw ProjectSession.staleEdit }
        let wordsURL = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        guard FileManager.default.fileExists(atPath: wordsURL.path) else {
            throw .user("no transcript (derived/words.json); run eday transcribe first")
        }
        if let initialProject {
            guard initialProject == project, project.canStartAutomaticEdit, let wordsDigest,
                  (try? Data(contentsOf: wordsURL)).map(ProjectSnapshot.digest(of:)) == wordsDigest else {
                throw .user("Project already edited or transcript changed. Reload before making a rough cut.")
            }
        }
        let transcript = try TranscriptFiles.read(WordTranscript.self, wordsURL)
        guard !transcript.words.contains(where: { $0.source != nil }) else {
            throw .user("This transcript is of the edited timeline, so there is nothing left to rough cut. Cut by words instead, or transcribe the original clip first.")
        }
        let src: Source
        if let id = transcript.source, let found = project.sources.first(where: { $0.id == id }) {
            src = found
        } else if let found = project.sources.first(where: { $0.role == .talent }) {
            src = found
        } else {
            throw .user("no talent source; run eday ingest <files>")
        }

        let wav = projectDir.appendingPathComponent("derived/audio/\(src.id).wav")
        if !FileManager.default.fileExists(atPath: wav.path) {
            do { _ = try await extractAudio(projectDir.appendingPathComponent(src.path), wav) } catch { throw .media(error) }
        }
        let silences: [ClosedRange<Double>]
        do { silences = try SilenceDetector.detect(wav: wav) } catch { throw .audio(error) }

        let result = EditDayCore.Roughcut.plan(
            words: transcript.words, silences: silences, sourceId: src.id, sourceDuration: src.duration)
        var byReason: [String: Double] = [:]
        for r in result.removed { byReason[r.reason.rawValue, default: 0] += r.duration }
        let texts = result.retakes.prefix(3).map { info -> String in
            let text = info.droppedWords.compactMap { transcript.words.indices.contains($0) ? transcript.words[$0].text : nil }
                .joined(separator: " ")
            return text.count > 70 ? String(text.prefix(67)) + "..." : text
        }
        var version: Int?
        if !dryRun {
            let cuts = result.cuts
            let updated = try wrapStore { () throws(StoreError) in
                try store.mutate(command: "roughcut") { p in
                    let previous = p
                    guard p == project, (expected == nil || (try? store.loadSnapshot()).map(EditBase.init) == expected), initialProject == nil ||
                        (try? Data(contentsOf: wordsURL)).map(ProjectSnapshot.digest(of:)) == wordsDigest else {
                        throw PipelineError.user("Project changed while cutting. Reload and retry.")
                    }
                    p.cuts = cuts
                    p.remapSections(from: previous)
                    return "\(counted(cuts.count, "cut")), kept \(Format.number(result.keptDuration, 1)) s"
                }
            }
            version = updated.version
        }
        return RoughcutSummary(
            source: src.id, keptSeconds: result.keptDuration, removedSeconds: result.removedDuration,
            removedByReason: byReason, cuts: result.cuts.count, retakes: result.retakes.count, retakeTexts: texts,
            dryRun: dryRun, version: version, silenceDetectorUnreliable: result.silenceDetectorUnreliable)
    }
}

extension Project {
    public var canStartAutomaticEdit: Bool {
        cuts.isEmpty && cutaways.isEmpty && captions.overrides.isEmpty && captions.boundaries.isEmpty
            && (compositionSections?.isEmpty ?? true)
    }
}
