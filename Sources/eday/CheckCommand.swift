import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct CheckCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "What to look at before export: missing files, black gaps, captions too fast to read, picture licenses.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "youtube, instagram or tiktok: check that platform's sound.") var platform: String?

    func run() async throws {
        let report = try await guarded { () throws(PipelineError) in
            try ExportChecks.run(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths()), platform: platform)
        }
        try Output.emit(report, lines: report.humanLines, json: global.json)
    }
}
