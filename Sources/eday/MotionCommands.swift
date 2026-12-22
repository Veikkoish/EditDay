import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct MotionTemplatesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "templates", abstract: "List the built-in templates and their params (* = required).")
    @Flag(help: "Print the templates with their params schemas as JSON.") var json = false

    func run() async throws {
        let templates = MotionPipeline().templates()
        try Output.emit(templates, lines: templates.isEmpty ? ["no templates installed"] : templates.map(\.humanLine), json: json)
    }
}

struct MotionAddCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add", abstract: "Render a motion graphic and show it over a range of words or at a time.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Template name (see eday motion templates).") var template: String?
    @Option(help: "Bespoke HTML page, copied into assets/motion/src/. Use only when no template fits.") var html: String?
    @Option(help: "What it is called on the timeline, e.g. \"Coil circles\".") var name: String?
    @Option(help: "First word index (see eday transcript).") var startWord: Int?
    @Option(help: "Last word index, inclusive.") var endWord: Int?
    @Option(help: "Start in timeline seconds, instead of words.") var at: Double?
    @Option(help: "Seconds shown, with --at.") var duration: Double?
    @Option(help: "G1 or G2 (drawn above G1).") var lane = "G1"
    @Option(help: "Template params as a JSON object.") var values: String?
    @Option(help: "File with the template params (JSON object).") var valuesFile: String?
    @Option(help: "Beat on a word: name=WORD. Repeatable.") var cue: [String] = []
    @Option(help: "scrim (default), solid or none.") var backdrop: String?

    func validate() throws {
        guard values == nil || valuesFile == nil else { throw ValidationError("use --values or --values-file, not both") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        guard let track = Cutaway.lane(named: lane) else { throw ValidationError("--lane must be G1 or G2") }
        var text = values
        if let valuesFile {
            guard let read = try? String(contentsOf: fileURL(valuesFile), encoding: .utf8) else {
                throw ValidationError("cannot read --values-file \(valuesFile)")
            }
            text = read
        }
        let request = MotionPipeline.AddRequest(template: template, html: html, startWord: startWord, endWord: endWord,
                                                at: at, duration: duration, lane: track, name: name, values: text, cues: cue, backdrop: backdrop)
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await MotionPipeline().add(request, paths: paths, projectDir: dir)
        }
        try Output.emit(summary, lines: summary.lines, json: global.json)
    }
}

struct MotionRenderCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "render", abstract: "Render motion pieces that are missing or stale (eday render also does this).")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Cutaway id (default: all motion cutaways).") var id: String?
    @Flag(help: "All motion cutaways (the default).") var all = false
    @Flag(help: "Render again even when the cached file is current.") var force = false

    func validate() throws {
        guard id == nil || !all else { throw ValidationError("give an id or --all, not both") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        let result = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await MotionPipeline().render(projectDir: dir, id: id, force: force)
        }
        // stdout stays a plain JSON array with --json; notes go to stderr.
        for note in result.notes.prefix(10) { FileHandle.standardError.write(Data("note: \(note)\n".utf8)) }
        let lines = result.pieces.isEmpty ? ["no motion cutaways to render"] : result.pieces.map(\.humanLine)
        try Output.emit(result.pieces, lines: lines, json: global.json)
    }
}

struct MotionGCCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "gc", abstract: "Delete cached renders that neither the project nor its last 20 versions use.")
    @OptionGroup var global: GlobalOptions
    @Flag(help: "List what would be deleted.") var dryRun = false

    func run() async throws {
        let paths = EditDayPaths()
        let result = try await guarded { () throws(PipelineError) in
            try MotionGC.gc(projectDir: ProjectResolver.resolve(explicit: global.project, paths: paths), dryRun: dryRun)
        }
        try Output.emit(result, lines: result.humanLines, json: global.json)
    }
}
