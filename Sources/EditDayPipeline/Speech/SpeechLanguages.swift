import EditDayCore
import EditDaySpeech
import Foundation

extension EditDayPaths {
    /// The model Whisper uses.
    public var whisperModel: URL { modelsDir.appendingPathComponent("ggml-large-v3-turbo.bin") }
}

/// Which languages can be transcribed here, for `eday languages` and the app.
public struct SpeechLanguagesReport: Codable, Sendable, Equatable {
    /// New projects start with it.
    public var defaultLanguage: String
    public var whisperModel: String?
    /// Codes the installed Whisper model knows; empty without a model.
    public var whisper: [String]
    public var appleInstalled: [String]
    /// Free downloads from Apple that only the user starts.
    public var appleDownloadable: [String]

    public var humanLines: [String] {
        func names(_ codes: [String]) -> String { codes.compactMap { SpeechLanguage($0) }.map { "\($0.name) (\($0.code))" }.joined(separator: ", ") }
        let model = switch whisper.count {
        case 0: "whisper: no model installed"
        case 1: "whisper: only English; \(whisperModel ?? "the model") is an English-only model"
        default: "whisper: \(whisper.count) languages, and auto to detect one: \(whisper.joined(separator: " "))"
        }
        return ["new projects: \(SpeechLanguage(stored: defaultLanguage).name)", model,
                "apple: " + (appleInstalled.isEmpty ? "none installed" : names(appleInstalled))]
            + (appleDownloadable.isEmpty ? [] : ["apple, after a free download (--download <code>): " + names(appleDownloadable)])
    }
}

public enum SpeechLanguages {
    public static func report(paths: EditDayPaths) async -> SpeechLanguagesReport {
        let config = (try? Config.load(paths: paths)) ?? Config(), apple = await AppleSpeechLanguages.all()
        let model = FileManager.default.fileExists(atPath: paths.whisperModel.path) ? paths.whisperModel : nil
        return SpeechLanguagesReport(
            defaultLanguage: SpeechLanguage(stored: config.speechLanguage).code, whisperModel: model?.lastPathComponent,
            whisper: model.flatMap(WhisperModel.languages(at:))?.map(\.code) ?? [],
            appleInstalled: apple.installed.map(\.code), appleDownloadable: apple.downloadable.map(\.code))
    }

    /// To choose from, English first: what the installed model knows, or only English.
    public static func whisperLanguages(paths: EditDayPaths) -> [SpeechLanguage] {
        let known = Set(WhisperModel.languages(at: paths.whisperModel) ?? [.english])
        return SpeechLanguage.all.filter { known.contains($0) || known.contains(SpeechLanguage(stored: $0.base)) }
    }

    /// What stands in the way of hearing `language` with Whisper, or nil.
    public static func whisperProblem(_ language: SpeechLanguage, paths: EditDayPaths) -> String? {
        WhisperModel.problem(with: language, at: paths.whisperModel)
    }

    /// Only ever because the user asked.
    public static func downloadApple(_ language: SpeechLanguage) async throws(PipelineError) {
        do throws(SpeechError) { try await AppleSpeechLanguages.download(language) } catch { throw .speech(error) }
    }

    /// The language new projects start with.
    public static func setDefault(_ language: SpeechLanguage, paths: EditDayPaths) throws(PipelineError) {
        try wrapStore { () throws(StoreError) in
            var config = try Config.load(paths: paths)
            guard config.speechLanguage != language.stored else { return }
            config.speechLanguage = language.stored
            try config.save(paths: paths)
        }
    }
}

extension ProjectSession {
    /// The language to transcribe in from now on. What was heard already stays as it is.
    @discardableResult
    public func setLanguage(_ language: SpeechLanguage, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        if snapshot.project.language == language.stored, EditBase(snapshot) == expected { return snapshot }
        return try await edit(command: "language", expected: expected) { project, _ throws(PipelineError) in
            project.language = language.stored
            return "language \(language.name)"
        }
    }
}
