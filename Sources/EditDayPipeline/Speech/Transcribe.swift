import EditDayCore
import EditDayMedia
import EditDaySpeech
import EditDayServices
import Foundation

/// What an engine factory needs to build an engine for one run.
public struct EngineContext: Sendable {
    public var paths: EditDayPaths
    public var config: Config
    public var projectDir: URL
    public var projectId: String
    public var audioDuration: Double
    public var language: SpeechLanguage = .english
    /// Receives 0…1 from engines that can tell (whisper).
    public var progress: (@Sendable (Double) -> Void)? = nil
}

public typealias EngineFactory = @Sendable (_ engine: String, _ context: EngineContext) throws(PipelineError) -> any SpeechEngine
public typealias AudioExtraction = @Sendable (_ source: URL, _ destination: URL) async throws(MediaError) -> Double

public struct TranscribeSummary: Codable, Sendable, Equatable {
    public var engine: String
    public var model: String?
    /// What was heard, as a code. `languageDetected` when nobody said so before.
    public var language: String?
    public var languageDetected: Bool?
    /// Captions made from a transcript in another language made way.
    public var captionsReplaced: Bool?
    public var source: String
    public var words: Int
    public var audioSeconds: Double
    public var elapsedSeconds: Double
    public var script: ScriptRef?
    public var corrections: Int
    public var examples: [String]
    /// Manual corrections applied.
    public var userCorrections: Int
    /// Manual corrections kept in project.json but not applied (their word could not be found).
    public var orphanedCorrections: Int
    /// Why script correction was skipped (e.g. "transcript too long").
    public var correctionSkipped: String?
    public var file: String
    public var version: Int

    public var humanLines: [String] {
        var lines = [
            "transcribed \(source) with \(engine)\(model.map { " (\($0))" } ?? ""): \(words) words, "
                + "\(Format.number(audioSeconds, 1)) s audio, \(Format.number(elapsedSeconds, 1)) s elapsed",
        ]
        if let language, languageDetected == true || !SpeechLanguage(stored: language).isEnglish {
            lines.append("language: \(SpeechLanguage(stored: language).name)" + (languageDetected == true ? " (detected)" : ""))
        }
        if captionsReplaced == true { lines.append("another language than before: typed caption texts and moved captions made way (eday undo brings them back)") }
        if let script {
            lines.append("script: \(script.name) (score \(script.score.map { Format.number($0, 2) } ?? "-"))")
        } else {
            lines.append("script: no script matched")
        }
        var corr = "corrections: \(corrections)"
        if !examples.isEmpty { corr += "  " + examples.joined(separator: ", ") }
        if userCorrections > 0 { corr += "  (+\(userCorrections) manual)" }
        lines.append(corr)
        if let correctionSkipped { lines.append("correction skipped: \(correctionSkipped)") }
        if orphanedCorrections > 0 { lines.append("\(orphanedCorrections) corrections orphaned (kept in project.json, not applied)") }
        lines.append("wrote derived/words.\(engine).json and \(file)  (project v\(version))")
        return lines
    }
}

public enum EngineFactories {
    /// whisper / apple / openai.
    public static let live: EngineFactory = { id, ctx throws(PipelineError) in
        switch id {
        case "whisper":
            return WhisperCppEngine(
                modelPath: ctx.paths.whisperModel,
                logURL: ctx.projectDir.appendingPathComponent("derived/logs/whisper.log"), language: ctx.language,
                progress: ctx.progress)
        case "apple":
            return AppleSpeechEngine(language: ctx.language)
        case "openai":
            let pricing: Pricing
            do { pricing = try Pricing.bundled() } catch let error as UsageError { throw .usage(error) } catch { throw .user("pricing: \(error)") }
            let ledger = UsageLedger(paths: ctx.paths, config: ctx.config, pricing: pricing)
            return OpenAIWhisperEngine(
                secrets: Secrets(paths: ctx.paths), ledger: ledger, project: ctx.projectId, audioDuration: ctx.audioDuration,
                language: ctx.language)
        default:
            throw .user("unknown speech engine '\(id)' (use apple, whisper or openai)")
        }
    }
}

public struct Transcribe: Sendable {
    public var paths: EditDayPaths
    public var engineFactory: EngineFactory
    public var extractAudio: AudioExtraction
    public var timelineAudio: TimelineAudioRender

    public init(
        paths: EditDayPaths, engineFactory: @escaping EngineFactory = EngineFactories.live,
        extractAudio: @escaping AudioExtraction = Transcribe.liveExtract,
        timelineAudio: @escaping TimelineAudioRender = Transcribe.liveTimelineAudio
    ) {
        self.paths = paths; self.engineFactory = engineFactory; self.extractAudio = extractAudio
        self.timelineAudio = timelineAudio
    }

    /// What a transcript is in: what the engine says, else what it was asked for.
    static func spoken(_ transcript: WordTranscript, asked: SpeechLanguage) -> String? {
        transcript.language ?? (asked.isEnglish || asked.isAuto ? nil : asked.code)
    }

    public static let liveExtract: AudioExtraction = { source, destination throws(MediaError) in
        try await AudioExtractor.extract(from: source, to: destination)
    }

    /// `language` nil = the project's; one that is given is kept in the project.
    public func run(engine: String? = nil, source: String? = nil, language: SpeechLanguage? = nil, projectDir: URL,
                    initialProject: Project? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> TranscribeSummary {
        let store = ProjectStore(directory: projectDir)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let engineId = initialProject == nil ? (engine ?? config.speechEngine) : "whisper"
        let wordsURL = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        if let initialProject {
            guard initialProject == project, project.canStartAutomaticEdit, project.transcript == nil,
                  !FileManager.default.fileExists(atPath: wordsURL.path) else {
                throw .user("Project or transcript already edited. Reload before transcribing.")
            }
        }

        let src: Source
        if let source {
            guard let found = project.sources.first(where: { $0.id == source }) else { throw .user("no source with id '\(source)'") }
            src = found
        } else {
            guard let found = project.sources.first(where: { $0.role == .talent }) else {
                throw .user("no talent source; run eday ingest <files>")
            }
            src = found
        }
        let started = Date()

        // 1. Audio.
        let audioURL = projectDir.appendingPathComponent("derived/audio/\(src.id).wav")
        let duration: Double
        do {
            duration = try await extractAudio(projectDir.appendingPathComponent(src.path), audioURL)
        } catch { throw .media(error) }

        let spoken = language ?? SpeechLanguage(stored: project.language)
        // 2. Vocabulary (from the linked script, else the project's script.md).
        let ownScript = TranscriptFiles.parseScript(projectDir: projectDir, path: project.script?.path ?? TranscriptFiles.scriptFile,
                                                    language: spoken)
        let vocabulary = TranscriptFiles.vocabulary(projectDir: projectDir, paths: paths, script: ownScript)

        // 3. Engine.
        let context = EngineContext(paths: paths, config: config, projectDir: projectDir, projectId: project.id, audioDuration: duration,
                                    language: spoken, progress: progress)
        let speech = try engineFactory(engineId, context)
        var raw: WordTranscript
        do { raw = try await speech.transcribe(audio: audioURL, hints: vocabulary) } catch { throw .speech(error) }
        raw.language = Self.spoken(raw, asked: context.language)
        raw = try await checked(raw, audio: audioURL, engine: engineId, context: context, hints: vocabulary)
        guard initialProject == nil || !raw.words.isEmpty else {
            throw .user("No speech detected in the first talent clip. Check its audio and retry.")
        }
        raw.source = src.id

        // 4. CLI script matching may copy files. App transcription uses only an already linked script.
        var link = project.script
        var ranked: [ScriptCandidate] = []
        if link == nil, initialProject == nil {
            ranked = ScriptMatching.rank(
                tokens: TranscriptFiles.tokens(raw), projectDir: projectDir, scriptsDir: config.scriptsURL(paths: paths))
            if let best = ranked.first, best.score >= config.scriptMatchThreshold {
                let plan = ScriptMatching.plan(best: best, project: project, projectDir: projectDir)
                try ScriptMatching.perform(copy: plan.copy)
                link = plan.link
            }
        }

        // 5. Correction + manual corrections -> words.json.
        let before = FileManager.default.fileExists(atPath: wordsURL.path) ? try? TranscriptFiles.read(WordTranscript.self, wordsURL) : nil
        let otherLanguage = before.map { $0.spoken.base != raw.spoken.base } ?? false
        let rebuilt = TranscriptFiles.rebuild(
            raw: raw, scriptPath: link?.path, corrections: ManualCorrections.kept(project.transcript?.corrections ?? [], from: before, for: raw),
            previousEngine: project.transcript?.engine, projectDir: projectDir, paths: paths)

        // 6. One mutation.
        let newLink = project.script == nil ? link : nil
        var replaced = false
        let backup = TranscriptBackup()
        defer { backup.discard() }
        let updated = try wrapStore { () throws(StoreError) in
            try store.mutate(command: "transcribe", onFailure: backup.restore) { p in
                // Words are tied to the recording, so other edits made meanwhile are fine: listening again takes minutes.
                guard p.sources.first(where: { $0.id == src.id }) == src, p.script == project.script, p.transcript == project.transcript,
                      initialProject == nil || !FileManager.default.fileExists(atPath: wordsURL.path) else {
                    throw PipelineError.user("The recording, script or transcript changed while transcribing. Transcribe again.")
                }
                // Hidden captions are times in the old recording. In another one they would hide whatever is said then.
                let old = try? TranscriptFiles.read(WordTranscript.self, wordsURL)
                if let before = old?.source, before != src.id { p.captions.suppressed = [] }
                // Texts typed over English cards say nothing about Finnish ones.
                if otherLanguage { replaced = p.captions.removeGenerated() }
                if let language { p.language = language.stored }
                if let old { Self.followWords(&p, from: old, to: rebuilt.transcript) }
                try backup.take(projectDir: projectDir, engine: raw.engine)
                try TranscriptFiles.write(raw, to: projectDir.appendingPathComponent(TranscriptFiles.rawFile(raw.engine)))
                try TranscriptFiles.writeWordsLocked(rebuilt.transcript, applied: rebuilt.applied, projectDir: projectDir)
                var t = p.transcript ?? Transcript(engine: raw.engine, file: TranscriptFiles.wordsFile)
                t.engine = raw.engine
                t.file = TranscriptFiles.wordsFile
                t.corrections = rebuilt.corrections
                p.transcript = t
                if let newLink { p.script = newLink }
                return "\(raw.engine): \(counted(raw.words.count, "word"))"
            }
        }
        return TranscribeSummary(
            engine: raw.engine, model: raw.model, language: raw.language, languageDetected: context.language.isAuto ? true : nil,
            captionsReplaced: replaced ? true : nil, source: src.id, words: raw.words.count, audioSeconds: duration,
            elapsedSeconds: Date().timeIntervalSince(started),
            script: link.map { ScriptRef(name: ($0.origin.map { URL(fileURLWithPath: $0).lastPathComponent }) ?? $0.path, score: $0.score) },
            corrections: rebuilt.scriptChanges.count, examples: TranscriptFiles.examples(rebuilt.scriptChanges),
            userCorrections: rebuilt.appliedCorrections, orphanedCorrections: rebuilt.orphanedCorrections,
            correctionSkipped: rebuilt.correctionSkipped, file: TranscriptFiles.wordsFile, version: updated.version)
    }
}
