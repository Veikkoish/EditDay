import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct BrollCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "broll", abstract: "Index and search local footage.",
        subcommands: [Search.self, Index.self], defaultSubcommand: Search.self)

    struct Search: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Search indexed footage by file name and on-screen text.")
        @Argument(help: "Words to look for.") var query: String
        @Option(help: "Maximum hits.") var limit: Int = 5
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            guard limit > 0 else { throw ValidationError("--limit must be at least 1") }
            let hits = try await guarded { () throws(PipelineError) in
                try await FootageIndex(paths: EditDayPaths()).search(query, limit: limit)
            }
            let lines = hits.isEmpty ? ["no matches (index footage with eday broll index --dir <folder>)"] : hits.map {
                String(format: "%.2f  %6.1f-%.1f  %@", $0.score, $0.start, $0.end, $0.path)
            }
            try Output.emit(hits, lines: lines, json: json)
        }
    }

    struct Index: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Index new or changed videos in a folder (1 frame per second, OCR + dHash).")
        @Option(help: "Footage folder, searched recursively. Read-only.") var dir: String
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            let paths = EditDayPaths()
            let url = paths.expand(dir)
            let summary = try await guarded { () throws(PipelineError) in
                do throws(FootageIndexError) {
                    return try await FootageIndex(paths: paths).update(dir: url) { line in
                        FileHandle.standardError.write(Data((line + "\n").utf8))
                    }
                } catch {
                    throw .user(error.message)
                }
            }
            try Output.emit(summary, lines: summary.humanLines, json: json)
        }
    }
}
