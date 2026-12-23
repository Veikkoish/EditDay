import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct CutListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cutlist", abstract: "Replace the cuts with an explicit list and link a recording to the camera clips.",
        discussion: """
            JSON: {"version": 14, "cuts": [{"source": "a", "in": 1.2, "out": 4.5, "note": "…"}],
                   "audio": {"track": "<track id>", "muteCamera": true, "links": [{"source": "a", "offset": -6.36}]}}
            `version` is the project version it was planned from. `offset` is the source time of recording time 0.
            """)
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Cut list JSON file.") var file: String
    @Flag(name: .customLong("dry-run"), help: "Check and show the plan without writing it.") var dryRun = false

    func run() async throws {
        let paths = EditDayPaths()
        let list: CutList
        do {
            list = try JSONDecoder().decode(CutList.self, from: Data(contentsOf: fileURL(file)))
        } catch {
            throw ValidationError("cannot read cut list \(file): \(ReadableDecoding.message(error))")
        }
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try ApplyCutList().run(list, dryRun: dryRun, projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}
