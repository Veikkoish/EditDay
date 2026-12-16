import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct HistoryCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "history", abstract: "List project versions; --revert N restores version N as a new version.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Restore the content of this version (written as a new version, command \"revert\").") var revert: Int?
    @Option(help: "Versions to list (max 27).") var limit = 20

    func run() async throws {
        let paths = EditDayPaths()
        let report = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try ShowHistory().run(revert: revert, limit: limit, projectDir: dir)
        }
        try Output.emit(report, lines: report.humanLines, json: global.json)
    }
}
