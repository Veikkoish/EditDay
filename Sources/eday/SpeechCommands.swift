import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct TranscribeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "transcribe", abstract: "Transcribe the talent source and link/correct against a script.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "apple, whisper or openai (default: config speechEngine).") var engine: String?
    @Option(help: "Source id (default: first talent source).") var source: String?
    @Flag(help: "Transcribe what the edited timeline plays, added audio tracks included.") var timeline = false

    func validate() throws {
        if timeline, source != nil { throw ValidationError("Use either --timeline or --source.") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await AgentActivity.during("transcribe", directory: dir) { () async throws(PipelineError) in
                if timeline { return try await Transcribe(paths: paths).runTimeline(engine: engine, projectDir: dir) }
                return try await Transcribe(paths: paths).run(engine: engine, source: source, projectDir: dir)
            }
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct ScriptCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "script", abstract: "Match or set the project's script.",
        subcommands: [ScriptMatchCommand.self, ScriptSetCommand.self])
}

struct ScriptMatchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "match", abstract: "Match the transcript against known scripts and link the best.")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try ScriptMatch(paths: paths).run(projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct ScriptSetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "set", abstract: "Copy a script file into the project and link it.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Script markdown file.") var file: String

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try ScriptSet(paths: paths).run(file: fileURL(file), projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct CaptionsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "captions", abstract: "Group the transcript into caption cards.")
    @OptionGroup var global: GlobalOptions
    @Flag(help: "Lowercase card text (CapCut style).") var lowercase = false

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try GenerateCaptions().run(lowercase: lowercase, projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct TranscriptCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "transcript", abstract: "Show the transcript as sentences with word indices.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "First word index.") var from: Int?
    @Option(help: "Last word index (inclusive).") var to: Int?

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try TranscriptView().run(from: from, to: to, projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct EvalCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "eval", abstract: "Score transcripts and captions against a reference folder.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Reference folder (transcript.gold.json, terms.json, captions.ref.json).") var ref: String
    @Option(help: "Score cutaway timing against this runs file instead of <ref>/cutaways.ref.json.") var cutawayRef: String?
    @Option(help: "Finished edit to score B-roll matching against (needs --footage).") var broll: String?
    @Option(help: "Footage folder the edit's cutaways come from (needs --broll).") var footage: String?

    func validate() throws {
        guard (broll == nil) == (footage == nil) else { throw ValidationError("--broll and --footage go together") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        let edit = broll.map { fileURL($0) }, folder = footage.map { paths.expand($0) }
        let runs = cutawayRef.map { fileURL($0) }
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await Eval(paths: paths).run(reference: fileURL(ref), projectDir: dir, broll: edit, footage: folder, cutawayRef: runs)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct UsageCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "usage", abstract: "Show metered API usage for a month.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "YYYY-MM (default: current UTC month).") var month: String?

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try UsageReport(paths: paths).run(month: month)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}
