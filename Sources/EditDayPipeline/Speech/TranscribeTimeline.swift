import EditDayCore
import EditDayMedia
import EditDaySpeech
import Foundation

public typealias TimelineAudioRender = @Sendable (_ inputs: RenderInputs, _ destination: URL) async throws(PipelineError) -> Double

/// Transcribing the edit itself: whatever the timeline plays now, from any mix of clips and audio tracks.
extension Transcribe {
    public static let liveTimelineAudio: TimelineAudioRender = { inputs, destination throws(PipelineError) in
        guard let dir = inputs.projectDir else { throw .user("no project folder") }
        do throws(RenderError) {
            return try await TimelineAudio.write(timeline: inputs.timeline, sources: inputs.sources, cutawayAssets: inputs.cutawayAssets,
                                                 audio: inputs.project.audioMix, projectDir: dir, to: destination)
        } catch { throw .render(error) }
    }

    /// Each word is anchored to the V1 clip playing under it, so captions follow later cuts. Replaces the
    /// transcript and the captions generated from the old one; word fixes and captions the user added stay.
    /// `clips`: listens to these on V1 instead, before they are put there.
    public func runTimeline(engine: String? = nil, language: SpeechLanguage? = nil, clips: [Cut]? = nil, projectDir: URL,
                            progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> TranscribeSummary {
        let store = ProjectStore(directory: projectDir)
        var played = try wrapStore { () throws(StoreError) in try store.load() }
        if let clips { (played.cuts, played.timelineCleared) = (clips, nil) }
        let project = played
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let inputs = try RenderInputs.load(project: project, projectDir: projectDir)
        guard !inputs.detailed.map.entries.isEmpty else {
            throw .user("Put a clip on V1 first. The transcript follows the picture.")
        }
        let started = Date()
        let audio = projectDir.appendingPathComponent("derived/audio/timeline.wav")
        let duration = try await timelineAudio(inputs, audio)

        let spoken = language ?? SpeechLanguage(stored: project.language)
        let script = TranscriptFiles.parseScript(projectDir: projectDir, path: project.script?.path ?? TranscriptFiles.scriptFile,
                                                 language: spoken)
        let context = EngineContext(paths: paths, config: config, projectDir: projectDir, projectId: project.id, audioDuration: duration,
                                    language: spoken, progress: progress)
        let speech = try engineFactory(engine ?? config.speechEngine, context)
        let vocabulary = TranscriptFiles.vocabulary(projectDir: projectDir, paths: paths, script: script)
        var heard: WordTranscript
        do { heard = try await speech.transcribe(audio: audio, hints: vocabulary) } catch { throw .speech(error) }
        heard.language = Self.spoken(heard, asked: context.language)
        heard = try await checked(heard, audio: audio, engine: engine ?? config.speechEngine, context: context, hints: vocabulary)
        let anchored = TimelineTranscript.anchor(heard, map: inputs.detailed.map)
        var raw = anchored.transcript
        if let id = raw.source, let source = project.sources.first(where: { $0.id == id }), !project.cuts.isEmpty {
            let shown = project.cuts.filter { $0.source == id && $0.freeze == nil }.reduce(0) { $0 + $1.out - $1.in }
            if shown < source.duration - 0.1 || project.cuts.contains(where: { $0.source != id }) { raw.ofEditedTimeline = true }
        }
        guard !raw.words.isEmpty else {
            throw .user("No speech heard on the timeline. Check that its audio is not muted.")
        }

        // Fixes made on a one-clip transcript name no clip; the old transcript says which one they meant.
        var corrections = project.transcript?.corrections ?? []
        if let old = inputs.words?.source {
            for i in corrections.indices where corrections[i].extras[ManualCorrections.sourceKey] == nil {
                corrections[i].extras[ManualCorrections.sourceKey] = .string(old)
            }
        }
        let rebuilt = TranscriptFiles.rebuild(raw: raw, scriptPath: project.script?.path, corrections: ManualCorrections.kept(corrections, from: inputs.words, for: raw),
                                              previousEngine: project.transcript?.engine, projectDir: projectDir, paths: paths)
        let backup = TranscriptBackup()
        defer { backup.discard() }
        let updated = try wrapStore { () throws(StoreError) in
            try store.mutate(command: "transcribe", onFailure: backup.restore) { p in
                // Words are tied to the footage, so cuts made meanwhile are fine; a changed sound or transcript is not.
                guard p.audioMix == project.audioMix, p.sources == project.sources, p.transcript == project.transcript else {
                    throw PipelineError.user("The audio or transcript changed while transcribing. Transcribe again.")
                }
                let current = try RenderInputs.load(project: p, projectDir: projectDir)
                if let language { p.language = language.stored }
                Self.releaseOldWords(&p, inputs: current, words: rebuilt.transcript)
                try backup.take(projectDir: projectDir, engine: raw.engine)
                try TranscriptFiles.write(raw, to: projectDir.appendingPathComponent(TranscriptFiles.rawFile(raw.engine)))
                try TranscriptFiles.writeWordsLocked(rebuilt.transcript, applied: rebuilt.applied, projectDir: projectDir)
                var t = p.transcript ?? Transcript(engine: raw.engine, file: TranscriptFiles.wordsFile)
                t.engine = raw.engine
                t.file = TranscriptFiles.wordsFile
                t.corrections = rebuilt.corrections
                p.transcript = t
                return "\(raw.engine): \(counted(raw.words.count, "word")) from the timeline"
            }
        }
        return TranscribeSummary(
            engine: raw.engine, model: raw.model, language: raw.language, languageDetected: context.language.isAuto ? true : nil,
            source: "timeline", words: raw.words.count, audioSeconds: duration,
            elapsedSeconds: Date().timeIntervalSince(started),
            script: project.script.map { ScriptRef(name: ($0.origin.map { URL(fileURLWithPath: $0).lastPathComponent }) ?? $0.path, score: $0.score) },
            corrections: rebuilt.scriptChanges.count, examples: TranscriptFiles.examples(rebuilt.scriptChanges),
            userCorrections: rebuilt.appliedCorrections, orphanedCorrections: rebuilt.orphanedCorrections,
            correctionSkipped: rebuilt.correctionSkipped, file: TranscriptFiles.wordsFile, version: updated.version)
    }

    /// Pictures and motion cues name words by number. After the same recording was heard again they move to the words now said at
    /// that moment. The words of another recording are other words: pictures then keep their place on the timeline.
    static func followWords(_ p: inout Project, from old: WordTranscript, to new: WordTranscript) {
        func source(_ i: Int, _ t: WordTranscript) -> String { t.words[i].source ?? t.source ?? "" }
        func next(_ i: Int, _ time: KeyPath<Word, Double>) -> Int? {
            guard old.words.indices.contains(i) else { return nil }
            let at = old.words[i][keyPath: time], recording = source(i, old)
            return new.words.indices.filter { source($0, new) == recording }
                .min { abs(new.words[$0][keyPath: time] - at) < abs(new.words[$1][keyPath: time] - at) }
        }
        for i in p.cutaways.indices {
            let picture = p.cutaways[i]
            func follow(_ anchor: Anchor, _ time: KeyPath<Word, Double>) -> Anchor? {
                guard case .word(let word) = anchor else { return anchor }
                return next(word, time).map { .word($0) }
            }
            if let start = follow(picture.start, \.start), let end = follow(picture.end, \.end) {
                p.cutaways[i].start = start
                p.cutaways[i].end = end
            } else if picture.manualRange == nil {
                p.cutaways[i].manualRange = TimelineBuilder.soloOutputRange(of: picture, project: p, words: old)
            }
            guard var params = picture.params?.objectValue, var cues = params["cues"]?.objectValue else { continue }
            for (name, cue) in cues {
                guard var value = cue.objectValue, let word = value["word"]?.doubleValue.map({ Int($0) }) else { continue }
                // A word of a recording that is no longer in the list: the template's own timing beats a random word.
                guard let now = next(word, \.start) else { cues[name] = nil; continue }
                value["word"] = .int(Int64(now))
                cues[name] = .object(value)
            }
            params["cues"] = .object(cues)
            p.cutaways[i].params = .object(params)
        }
    }

    /// Lets go of everything that points into the old word list: overlays keep their place on the timeline, motion
    /// cues move to the word now at that moment, and captions made from the old words make way for the new ones.
    static func releaseOldWords(_ p: inout Project, inputs: RenderInputs, words: WordTranscript) {
        let map = inputs.detailed.map
        let old = inputs.words
        let fallback = old?.source ?? p.sources.first { $0.role == .talent }?.id ?? ""
        let placed = words.words.indices.compactMap { i in
            map.outputStart(ofWord: i, in: words.words, sourceId: words.source ?? fallback).map { (index: i, start: $0) }
        }
        for i in p.cutaways.indices {
            var usesWords = false
            if case .word = p.cutaways[i].start { usesWords = true }
            if case .word = p.cutaways[i].end { usesWords = true }
            if usesWords, p.cutaways[i].manualRange == nil,
               let range = TimelineBuilder.soloOutputRange(of: p.cutaways[i], project: p, words: old) {
                p.cutaways[i].manualRange = range
            }
            guard var params = p.cutaways[i].params?.objectValue, var cues = params["cues"]?.objectValue, let old else { continue }
            for (name, cue) in cues {
                guard var value = cue.objectValue, let word = value["word"]?.doubleValue.map({ Int($0) }),
                      let start = map.outputStart(ofWord: word, in: old.words, sourceId: fallback),
                      let next = placed.min(by: { abs($0.start - start) < abs($1.start - start) }) else { continue }
                value["word"] = .int(Int64(next.index))
                cues[name] = .object(value)
            }
            params["cues"] = .object(cues)
            p.cutaways[i].params = .object(params)
        }
        p.captions.removeGenerated()
    }
}
