import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct AssetsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "assets", abstract: "Search and fetch photos and clips.",
        subcommands: [AssetsSearchCommand.self, AssetsFetchCommand.self])
}

struct AssetsSearchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search", abstract: "Search for images or clips; results are saved for eday assets fetch.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Search query.") var query: String
    @Option(help: "brave (paid per query), openverse, wikipedia or giphy.") var source = "openverse"
    @Option(help: "Results to return (1–20).") var limit = 8

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await AssetSearch(paths: paths).search(query, source: source, limit: limit, projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct AssetsFetchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fetch", abstract: "Download result n of the last search into assets/, with its source sidecar.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Result number from eday assets search.") var n: Int

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await AssetSearch(paths: paths).fetch(n, projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}
