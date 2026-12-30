import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

/// `--at-version` for edits based on what `eday here` or `eday timeline` showed.
struct EditOptions: ParsableArguments {
    @OptionGroup var global: GlobalOptions
    @Option(help: "Refuse the edit unless the project is still at this version (as shown by eday here).") var atVersion: Int?
}

enum AgentCommand {
    static func run(_ options: EditOptions, _ body: (AgentEdits) async throws(PipelineError) -> AgentEditResult) async throws {
        try await run(options.global, atVersion: options.atVersion, body)
    }

    static func run(_ global: GlobalOptions, atVersion: Int? = nil,
                    _ body: (AgentEdits) async throws(PipelineError) -> AgentEditResult) async throws {
        let result = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())
            return try await AgentActivity.during("edit", directory: dir) { () async throws(PipelineError) in
                try await body(AgentEdits(projectDir: dir, atVersion: atVersion))
            }
        }
        try Output.emit(result, lines: result.lines, json: global.json)
    }

    /// JSON given inline, or as `@file`.
    static func json(_ text: String) throws -> JSONValue {
        let data: Data
        if text.hasPrefix("@") {
            guard let read = try? Data(contentsOf: fileURL(String(text.dropFirst()))) else { throw ValidationError("cannot read \(text.dropFirst())") }
            data = read
        } else { data = Data(text.utf8) }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw ValidationError("not valid JSON: \(text.prefix(60))") }
        return value
    }
}

struct HereCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "here", abstract: "What the user points at in the app: selection, open mark, playhead.")
    @Flag(help: "Print as JSON.") var json = false
    @Flag(help: "For the Claude Code prompt hook: silent without the app, never fails.") var hook = false

    func run() async throws {
        let paths = EditDayPaths()
        if hook {
            guard let report = try? await HereReport.load(paths: paths) else { return }
            print("<editday-ui>")
            report.humanLines.prefix(30).forEach { print($0) }
            print("\"This\" and \"here\" in an EditDay request mean the items above. Change one with: "
                + "\(Bundle.main.executablePath ?? "eday") set <id> <key>=<value> --project <project> --at-version \(report.version)")
            print("</editday-ui>")
            return
        }
        guard let report = try await guarded({ () throws(PipelineError) in try await HereReport.load(paths: paths) }) else {
            FileHandle.standardError.write(Data("eday: EditDay is not open with a project\n".utf8))
            throw ExitCode(1)
        }
        try Output.emit(report, lines: report.humanLines, json: json)
    }
}

struct TimelineCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "timeline", abstract: "Everything on the timeline: ids, names, lanes, times and editable settings.")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let report = try await guarded { () throws(PipelineError) in
            try await TimelineReport.load(projectDir: ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths()))
        }
        var lines = report.humanLines
        if lines.count > 30 { lines = Array(lines.prefix(29)) + ["… \(lines.count - 29) more lines; use --json"] }
        try Output.emit(report, lines: lines, json: global.json)
    }
}

struct SetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set", abstract: "Change settings of one graphic, photo, video overlay or V1 clip, as one undo step.",
        discussion: """
            Clip: name, start, end, duration, in, lane (G1, G2, V2…), x, y, scale, opacity, rotation (clockwise
            degrees), fadeIn, fadeOut, hidden, sound, backdrop,
            animateIn and animateOut ("slide up 0.4", pop, scale, none; text cards also animateIn="type 1.5"),
            placement (full, top, bottom, left, right: split screen with the speaker), share (0.2–0.8 of the picture for it), gap (0–0.05).
            Motion graphic: values.<setting>=…  (empty = default). Marks on a picture: h2.width=0.02, or marks.width=0.02 for
            all; fields name, width, color, shape, grow (1.2 = bigger, 0.9 = tighter), soft, dim, round, x, y, w, h, draw, start,
            until. Times are timeline seconds.
            A V1 clip (V1:c3) takes x, y, scale, opacity, fadeIn, fadeOut (picture only, from and to black), hidden, rotation
            (clockwise degrees, any angle; it always fills the frame), flipX (mirror left to right) and flipY; or the fields of its marks.
            """)
    @OptionGroup var options: EditOptions
    @Argument(help: "Clip id (see eday here, eday timeline).") var id: String
    @Argument(help: "key=value …") var fields: [String]

    func run() async throws {
        try await AgentCommand.run(options) { edits throws(PipelineError) in
            var changes: [AgentField] = []
            for field in fields { changes.append(try AgentField(field)) }
            return try await edits.set(id, changes) { LiveLine.say("Finding faces \(Int($0 * 100)) %") }
        }
    }
}

struct TextCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "text", abstract: "Add an editable text card on G1.")
    @OptionGroup var options: EditOptions
    @Argument(help: "The text.") var text: String
    @Option(help: "Start, timeline seconds.") var at: Double
    @Option(help: "Title, Lower third, Big word, Subtitle, Quote, Stat or Name tag.") var preset = "Title"

    func run() async throws {
        try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.addText(text, preset: preset, at: at) }
    }
}

struct WordsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "words", abstract: "Cut or restore transcript words.", subcommands: [Cut.self, Restore.self])

    struct Range: ParsableArguments {
        @OptionGroup var options: EditOptions
        @Argument(help: "First word index (see eday transcript).") var first: Int
        @Argument(help: "Last word index, inclusive.") var last: Int

        func validate() throws {
            guard first >= 0, last >= first else { throw ValidationError("invalid word range") }
        }

        func apply(keep: Bool) async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.words(first...last, keep: keep) }
        }
    }

    struct Cut: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove words from the video.")
        @OptionGroup var range: Range
        func run() async throws { try await range.apply(keep: false) }
    }

    struct Restore: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Bring removed words back.")
        @OptionGroup var range: Range
        func run() async throws { try await range.apply(keep: true) }
    }
}

struct UndoCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "undo", abstract: "Undo the last edit (the app's own undo).")
    @OptionGroup var options: EditOptions

    func run() async throws {
        try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.undo() }
    }
}

struct FrameCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "frame", abstract: "Write the edited frame at a time to a PNG and print its path.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Timeline seconds.") var time: Double

    func run() async throws {
        let url = try await guarded { () throws(PipelineError) in
            try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).frame(at: time)
        }
        try Output.emit(["file": url.path], lines: [url.path], json: global.json)
    }
}
