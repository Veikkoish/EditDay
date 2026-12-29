import EditDayCore
import Foundation

/// What became of a subtitle file.
public struct SubtitleImportSummary: Codable, Sendable, Equatable {
    public var version: Int
    public var imported: Int
    /// Set when the file went in as a translation.
    public var language: String?
    /// What was left out or changed, in words.
    public var notes: [String]

    public var humanLines: [String] {
        let what = language.flatMap(SpeechLanguage.init).map { "\($0.name) for \(imported) caption\(imported == 1 ? "" : "s")" }
            ?? "\(imported) caption\(imported == 1 ? "" : "s") imported"
        return ["\(what) (v\(version))"] + notes
    }
}

extension ProjectSession {
    /// One undo step. `language` other than the spoken one: the text goes beside the captions as that translation.
    public func importSubtitles(_ file: URL, language: SpeechLanguage? = nil, expected: EditBase) async throws(PipelineError) -> SubtitleImportSummary {
        let parsed = try Self.subtitles(in: file)
        var project = content.inputs.project
        // Captions that are there now must not stretch the video.
        project.captions.manual = []
        let inputs = content.inputs
        let duration = TimelineBuilder.build(project: project, words: inputs.words, captions: inputs.cards, style: inputs.style).duration
        let fit = SubtitleImport.fit(parsed.cues, duration: duration)
        guard !fit.cues.isEmpty else {
            throw .user(parsed.cues.isEmpty ? "Every subtitle in the file is empty or has no length."
                        : "Every subtitle in the file starts after the video ends (\(String(format: "%.1f", duration)) s).")
        }
        let spoken = content.inputs.words?.spoken ?? SpeechLanguage(stored: content.inputs.project.captions.shown == nil ? content.inputs.style.language : nil)
        let translation = language.flatMap { $0.isAuto || $0 == spoken ? nil : $0 }
        var notes = Self.notes(parsed, fit)
        var count = fit.cues.count
        let saved: ProjectSnapshot
        if let translation {
            let units = self.content.translation(translation)
            guard !units.isEmpty else { throw .user("There are no captions to translate. Make captions first, or import the file without a language.") }
            let texts = SubtitleImport.translation(fit.cues, units: units, detailed: content.inputs.detailed)
            guard !texts.texts.isEmpty else { throw .user("No subtitle in the file is said at the same time as a caption.") }
            if texts.unplaced > 0 { notes.append("left out: \(texts.unplaced) with no caption at that time") }
            if texts.untranslated > 0 { notes.append("still in the original: \(texts.untranslated) captions") }
            count = texts.texts.count
            let digest = content.wordsDigest
            saved = try await edit(command: "subtitles-import", expected: expected) { project, content throws(PipelineError) in
                guard content.wordsDigest == digest else { throw Self.transcriptChanged }
                _ = CaptionTranslations.set(texts.texts, language: translation, project: &project, detailed: content.inputs.detailed, words: content.inputs.words?.words)
                project.captions.shown = translation.code
                return "imported \(translation.name) subtitles"
            }
        } else {
            saved = try await edit(command: "subtitles-import", expected: expected) { project, content throws(PipelineError) in
                SubtitleImport.replace(fit.cues, project: &project) { "srt-\(UUID().uuidString)" }
                return "imported \(fit.cues.count) captions"
            }
        }
        return SubtitleImportSummary(version: saved.version, imported: count, language: translation?.code, notes: notes)
    }

    @discardableResult
    public func useAutomaticCaptions(expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard SubtitleImport.hasImported(snapshot.project) else { throw .user("there are no imported captions to take away") }
        return try await edit(command: "captions-automatic", expected: expected) { project, _ throws(PipelineError) in
            SubtitleImport.restoreAutomatic(&project)
            return "automatic captions again"
        }
    }

    static func subtitles(in file: URL) throws(PipelineError) -> SubtitleParser.Parsed {
        let data: Data
        do {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw PipelineError.user("\(file.lastPathComponent) is not a file.") }
            guard values.fileSize ?? 0 <= SubtitleParser.maxBytes else { throw PipelineError.user(SubtitleParser.Failure.tooLarge.message) }
            data = try Data(contentsOf: file)
        } catch let error as PipelineError {
            throw error
        } catch { throw .user("Cannot read \(file.path): \(error.localizedDescription)") }
        do { return try SubtitleParser.parse(data) } catch { throw .user(error.message) }
    }

    private static func notes(_ parsed: SubtitleParser.Parsed, _ fit: SubtitleImport.Fit) -> [String] {
        [(fit.pastEnd, "left out: %d after the end of the video"), (fit.shortened, "cut short: %d at the end of the video"),
         (parsed.empty, "left out: %d empty"), (parsed.zeroLength, "left out: %d with no length"),
         (parsed.joined, "joined: %d that started at the same time"), (parsed.trimmed, "ended early: %d that overlapped the next"),
         (parsed.stray, "ignored: %d lines that belong to no subtitle")]
            .compactMap { count, text in count > 0 ? text.replacingOccurrences(of: "%d", with: String(count)) : nil }
    }
}
