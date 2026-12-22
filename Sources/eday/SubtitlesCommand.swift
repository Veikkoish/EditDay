import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct SubtitlesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "subtitles", abstract: "Save the captions as an .srt file for YouTube.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Output file (default: renders/<id>-v<version>.srt).") var out: String?

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try SubtitleExport.run(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: paths), out: out.map(fileURL))
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}
