import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct SubtitlesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "subtitles", abstract: "Save the captions as an .srt or .vtt file, or import one.",
        subcommands: [SubtitlesExportCommand.self, SubtitlesImportCommand.self], defaultSubcommand: SubtitlesExportCommand.self)
}

struct SubtitlesExportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "export", abstract: "Save the captions as an .srt or .vtt file for YouTube.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Output file (default: renders/<id>-v<version>.srt; .<language>.srt when not English).") var out: String?
    @Flag(help: "WebVTT (.vtt), which also names the language inside.") var vtt = false
    @Option(help: "One language of the captions: a translation, or original (default: the one shown).") var language: String?

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try SubtitleExport.run(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: paths), out: out.map(fileURL),
                                   format: vtt ? .vtt : .srt, language: language)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}
