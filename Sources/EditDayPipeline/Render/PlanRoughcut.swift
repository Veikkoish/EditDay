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
    /// Names of the overlays that sat on removed footage and went with it.
    public var removedOverlays: [String] = []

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
        if let note = Self.overlayNote(removedOverlays) { lines.append(note) }
        if silenceDetectorUnreliable {
            lines.append("warning: silence detector found no silences despite long word gaps; gaps cut by word timing")
        }
        if let version { lines.append("wrote cuts to project.json (v\(version))") } else if !dryRun { lines.append("nothing to cut") }
        return lines
    }

    /// Says what went with the footage; nil when nothing did.
    static func overlayNote(_ names: [String]) -> String? {
        guard let first = names.first else { return nil }
        return names.count == 1 ? "\(first) was on removed footage and goes too"
            : "\(names.count) overlays were on removed footage and go too: " + names.prefix(5).joined(separator: ", ") + (names.count > 5 ? ", …" : "")
    }

    static func overlays(of before: Project, missingIn after: Project) -> [String] {
        let left = Set(after.cutaways.map(\.id))
        return before.cutaways.filter { !left.contains($0.id) }.map(\.title)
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
        let transcript = try TranscriptFiles.read(WordTranscript.self, wordsURL)
        if let initialProject {
            guard initialProject == project, project.canStartAutomaticEdit || transcript.followsTimeline, let wordsDigest,
                  (try? Data(contentsOf: wordsURL)).map(ProjectSnapshot.digest(of:)) == wordsDigest else {
                throw .user("Project already edited or transcript changed. Reload before making a rough cut.")
            }
        }
        let plan = try await self.plan(project, transcript: transcript, projectDir: projectDir)
        var summary = plan.summary
        summary.dryRun = dryRun
        if !dryRun, transcript.followsTimeline ? plan.summary.removedSeconds > 0 : true {
            let updated = plan.project, line = "\(counted(updated.cuts.count, "cut")), kept \(Format.number(plan.playing, 1)) s"
            summary.version = try wrapStore { () throws(StoreError) in
                try store.mutate(command: "roughcut") { p in
                    guard p == project, expected == nil || (try? store.loadSnapshot()).map(EditBase.init) == expected, initialProject == nil ||
                        (try? Data(contentsOf: wordsURL)).map(ProjectSnapshot.digest(of:)) == wordsDigest else {
                        throw PipelineError.user("Project changed while cutting. Reload and retry.")
                    }
                    p = updated
                    return line
                }
            }.version
        }
        return summary
    }
}

extension PlanRoughcut {
    /// A project after a rough cut, not saved yet.
    struct Plan: Sendable {
        var project: Project
        var summary: RoughcutSummary
        /// Seconds left on the timeline.
        var playing: Double
    }

    /// Works out the cuts of `project`, which need not be the saved one. `pacing` nil = the calm default.
    func plan(_ project: Project, transcript: WordTranscript, pacing: StylePacing? = nil, projectDir: URL) async throws(PipelineError) -> Plan {
        let usual = RoughcutOptions(language: transcript.spoken), options = pacing?.applied(to: usual) ?? usual
        // Its gaps can be speech that was cut away, which planning from the recording would bring back.
        if transcript.followsTimeline { return await planTimeline(project, transcript, options: options, projectDir: projectDir) }
        let src: Source
        if let id = transcript.source, let found = project.sources.first(where: { $0.id == id }) {
            src = found
        } else if let found = project.sources.first(where: { $0.role == .talent }) {
            src = found
        } else {
            throw .user("no talent source; run eday ingest <files>")
        }

        // The new cuts replace the timeline, so another recording on it would be gone.
        if let other = project.cuts.first(where: { $0.source != src.id }) {
            throw .user("The timeline also plays \(other.source), but only \(src.id) was transcribed. "
                + "Run eday transcribe --timeline first, then rough cut everything together.")
        }
        // New cuts play the camera sound again, on top of the sound that was taken out of it.
        guard !ExtractedSound.isUsed(in: project) else {
            throw .user("A clip's sound is on its own track, and a new rough cut would play it twice. "
                + "Run eday transcribe --timeline first, then rough cut the timeline as it is.")
        }
        guard PrecisionPicture.playsInOrder(project) || project.timelineCleared == true || (project.captions.manual.isEmpty && !project.cutaways.contains { $0.manualRange != nil }) else {
            throw .user("The clips were rearranged or sped up, so a new rough cut would leave titles, pictures and captions over the wrong words. "
                + "Run eday transcribe --timeline first, then rough cut the timeline as it is.")
        }
        let silences = try await silences(of: src, projectDir: projectDir)
        let result = EditDayCore.Roughcut.plan(
            words: transcript.words, silences: silences, sourceId: src.id, sourceDuration: src.duration, options: options)
        var byReason: [String: Double] = [:]
        for r in result.removed { byReason[r.reason.rawValue, default: 0] += r.duration }
        var planned = project
        PrecisionPicture.replaceCuts(&planned, with: result.cuts, duration: src.duration)
        return Plan(project: planned, summary: RoughcutSummary(
            source: src.id, keptSeconds: result.keptDuration, removedSeconds: result.removedDuration,
            removedByReason: byReason, cuts: result.cuts.count, retakes: result.retakes.count,
            retakeTexts: Self.texts(result.retakes, transcript.words), dryRun: true, version: nil,
            silenceDetectorUnreliable: result.silenceDetectorUnreliable,
            removedOverlays: RoughcutSummary.overlays(of: project, missingIn: planned)), playing: result.keptDuration)
    }

    /// Up to three dropped attempts.
    private static func texts(_ retakes: [RetakeInfo], _ words: [Word]) -> [String] {
        retakes.prefix(3).map { info in
            let text = TextPieces.join(info.droppedWords.compactMap { words.indices.contains($0) ? words[$0].text : nil })
            return text.count > 70 ? String(text.prefix(67)) + "..." : text
        }
    }

    func silences(of source: Source, projectDir: URL) async throws(PipelineError) -> [ClosedRange<Double>] {
        let wav = projectDir.appendingPathComponent("derived/audio/\(source.id).wav")
        if !FileManager.default.fileExists(atPath: wav.path) {
            do { _ = try await extractAudio(projectDir.appendingPathComponent(source.path), wav) } catch { throw .media(error) }
        }
        do { return try SilenceDetector.detect(wav: wav) } catch { throw .audio(error) }
    }

    /// Cuts what the timeline plays now, every recording on it included.
    private func planTimeline(_ project: Project, _ transcript: WordTranscript, options: RoughcutOptions, projectDir: URL) async -> Plan {
        let cuts = TimelineBuilder.effectiveCuts(project)
        var silences: [String: [ClosedRange<Double>]] = [:]
        let speaking = Set(transcript.words.compactMap { $0.source ?? transcript.source })
        for source in project.sources where speaking.contains(source.id) {
            // A camera without sound says nothing about pauses, so none are cut there.
            silences[source.id] = (try? await self.silences(of: source, projectDir: projectDir)) ?? []
        }
        let plan = TimelineRoughcut.plan(words: transcript, project: project, silences: silences, options: options)
        let removedSeconds = plan.removed.reduce(0) { $0 + $1.duration }
        var updated = project
        TimelineRoughcut.apply(plan.removed, to: &updated)
        return Plan(project: updated, summary: RoughcutSummary(
            source: "timeline", keptSeconds: TimelineMap(cuts: cuts).duration - removedSeconds, removedSeconds: removedSeconds,
            removedByReason: Dictionary(plan.removed.map { ($0.reason.rawValue, $0.duration) }, uniquingKeysWith: +),
            cuts: updated.cuts.count, retakes: plan.retakes.count, retakeTexts: Self.texts(plan.retakes, plan.words), dryRun: true, version: nil,
            silenceDetectorUnreliable: plan.silenceDetectorUnreliable,
            removedOverlays: RoughcutSummary.overlays(of: project, missingIn: updated)), playing: TimelineMap(cuts: updated.cuts).duration)
    }
}

extension Project {
    public var canStartAutomaticEdit: Bool {
        cuts.isEmpty && cutaways.isEmpty && captions.overrides.isEmpty && captions.boundaries.isEmpty
            && (compositionSections?.isEmpty ?? true)
    }
}
