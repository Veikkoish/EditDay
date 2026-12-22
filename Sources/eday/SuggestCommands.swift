import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct SuggestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "suggest", abstract: "Preview local editor suggestions without changing the project.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Accept one filler/pause suggestion id after previewing it.") var accept: String?
    @Option(help: "Project version shown when previewing.") var version: Int?
    @Option(help: "Project digest from eday suggest --json.") var digest: String?
    @Option(help: "Transcript digest from eday suggest --json.") var wordsDigest: String?

    func run() async throws {
        let paths = EditDayPaths()
        if let accept {
            guard let version, let digest, let wordsDigest else {
                throw ValidationError("--accept requires --version, --digest and --words-digest from the preview state.")
            }
            let dir = try await guarded { () throws(PipelineError) in try ProjectResolver.resolve(explicit: global.project, paths: paths) }
            let session = try await ProjectSession.open(dir, watch: false)
            let result = try await session.acceptSuggestion(id: accept, expected: EditBase(version: version, digest: digest), wordsDigest: wordsDigest)
            let output: JSONValue = ["id": .string(accept), "version": .int(Int64(result.version)), "digest": .string(result.digest)]
            try Output.emit(output, lines: ["Accepted \(accept); project v\(result.version). Use eday history to undo."], json: global.json)
            return
        }
        let preview = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try EditorSuggestions.preview(projectDir: dir)
        }
        var lines = ["Preview only. No changes made."]
        lines += preview.suggestions.prefix(29).map {
            "\($0.kind.rawValue) \(String(format: "%.2f", $0.start))–\(String(format: "%.2f", $0.end))s  \($0.title)  \($0.detail)"
        }
        try Output.emit(preview, lines: lines, json: global.json)
    }
}
