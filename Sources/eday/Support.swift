import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct GlobalOptions: ParsableArguments {
    @Option(name: .long, help: "Project directory (default: the active project).")
    var project: String?

    @Flag(name: .long, help: "Print the summary as JSON.")
    var json = false
}

enum Output {
    static func emit<T: Encodable>(_ value: T, lines: [String], json: Bool) throws {
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(value), as: UTF8.self))
        } else {
            lines.prefix(30).forEach { print($0) }
        }
    }
}

/// Runs a use case; prints `eday: <message>` to stderr and exits with the mapped code on failure.
func guarded<T>(_ body: () async throws(PipelineError) -> T) async throws -> T {
    do {
        return try await body()
    } catch {
        let hint = error.isDamagedProject ? "; eday history lists the saved versions, and --revert <N> brings one back" : ""
        FileHandle.standardError.write(Data("eday: \(error.message)\(hint)\n".utf8))
        throw ExitCode(error.exitCode)
    }
}

func fileURL(_ path: String) -> URL {
    EditDayPaths().expand(path)
}
