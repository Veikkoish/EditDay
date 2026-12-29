import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct SubtitlesImportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "import",
        abstract: "Use an .srt or .vtt file as the captions, or as their translation.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "The .srt or .vtt file.") var file: String?
    @Option(help: "Language of the file. Not the spoken one: it goes beside the captions as that translation.") var language: String?
    @Flag(help: "Take imported captions away: back to the automatic ones.") var automatic = false

    func validate() throws {
        guard (file == nil) == automatic else { throw ValidationError("Give a subtitle file, or --automatic.") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        if automatic {
            let result = try await guarded { () throws(PipelineError) in
                let opened = try await AgentEdits(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: paths)).open()
                return try await opened.session.useAutomaticCaptions(expected: opened.base)
            }
            try Output.emit(["version": result.version], lines: ["automatic captions again (v\(result.version))"], json: global.json)
            return
        }
        guard let file else { return }
        let source = fileURL(file)
        let summary = try await guarded { () throws(PipelineError) in
            let wanted: SpeechLanguage? = if let language { try AgentEdits.language(language) } else { nil }
            let opened = try await AgentEdits(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: paths)).open()
            return try await opened.session.importSubtitles(source, language: wanted, expected: opened.base)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}
