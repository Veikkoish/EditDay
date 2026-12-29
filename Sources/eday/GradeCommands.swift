import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct GradeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "grade", abstract: "Look at and change colors: correct clips, put looks on the video.",
        discussion: """
            Targets: video (one grade over the whole video, but for clips you exclude), clips (every clip's own grade), or clip ids (V1:c3, a photo or video overlay).
            Correct clips first, then put a look on the video. Every command is one undo step and shows live in the app.
            """,
        subcommands: [Show.self, Auto.self, Set.self, Match.self, Look.self, LUT.self, Looks.self, SaveLook.self, Copy.self, Reset.self, Include.self, Exclude.self, Sheet.self],
        defaultSubcommand: Show.self)

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "How the clips measure and what is set on them (default).")
        @OptionGroup var global: GlobalOptions

        func run() async throws {
            let report = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).gradeReport()
            }
            var lines = report.humanLines
            if lines.count > 30 { lines = Array(lines.prefix(29)) + ["… \(lines.count - 29) more lines; use --json"] }
            try Output.emit(report, lines: lines, json: global.json)
        }
    }

    struct Auto: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Correct exposure, tone and white balance from what clips measure.")
        @OptionGroup var options: EditOptions
        @Argument(help: "clips (all but photos) or ids.") var targets = ["clips"]
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.autoGrade(targets) } }
    }

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Set values, or nudge them with += and -=.",
            discussion: "eday grade set video temperature+=0.1 lift.hue=200 lift.amount=0.1\n\nValues: \(GradeField.help).")
        @OptionGroup var options: EditOptions
        @Flag(help: "Also change every other clip of the same file.") var sameFootage = false
        @Argument(help: "Targets, then key=value …") var words: [String]

        func validate() throws {
            guard words.contains(where: { !$0.contains("=") }) else { throw ValidationError("say what to grade: video, clips or an id") }
            guard words.contains(where: { $0.contains("=") }) else { throw ValidationError("give at least one key=value") }
        }

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in
                try await edits.setGrade(words.filter { !$0.contains("=") }, fields: words.filter { $0.contains("=") }, sameFootage: sameFootage)
            }
        }
    }

    struct Match: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Correct clips until they measure like another one.")
        @OptionGroup var options: EditOptions
        @Argument(help: "The clip to match.") var reference: String
        @Argument(help: "clips or ids to change.") var targets: [String]
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.matchGrade(reference, targets) } }
    }

    struct Look: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Put a look on the video or on clips; none removes it.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Look name (eday grade looks), or none.") var name: String
        @Argument(help: "video, clips or ids.") var targets = ["video"]
        @Option(help: "Strength, 0 to 1 (default 1).") var amount: Double?

        func validate() throws { if let amount, !(0...1).contains(amount) { throw ValidationError("--amount must be 0 to 1") } }
        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.applyLook(name, targets, amount: amount) }
        }
    }

    struct LUT: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "lut", abstract: "Put a .cube LUT on the video or on clips; none removes it.",
            discussion: """
                The file is copied into the project. It is drawn after the corrections and before a look, on Rec.709 colors:
                a LUT made for log footage expects log footage. Strength later: eday grade set video lut.amount=0.5.
                """)
        @OptionGroup var options: EditOptions
        @Argument(help: "A .cube file (1D, or 3D up to 65 points a side), or none.") var file: String
        @Argument(help: "video, clips or ids.") var targets = ["video"]
        @Option(help: "Strength, 0 to 1 (default 1).") var amount: Double?

        func validate() throws { if let amount, !(0...1).contains(amount) { throw ValidationError("--amount must be 0 to 1") } }
        func run() async throws {
            let url = file.lowercased() == "none" ? nil : fileURL(file)
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.applyLUT(url, targets, amount: amount) }
        }
    }

    struct Looks: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the looks, saved ones first.")
        @Flag(help: "Print as JSON.") var json = false
        func run() async throws {
            let library = LookLibrary(), mine = Swift.Set(library.saved.map(\.id)), all = library.all
            try Output.emit(all, lines: all.map { "\($0.name)\(mine.contains($0.id) ? " (saved)" : "")\($0.note.isEmpty ? "" : ": \($0.note)")" }, json: json)
        }
    }

    struct SaveLook: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Save a grade as a look for every project.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Name.") var name: String
        @Option(help: "Whose grade: video or a clip id.") var from = "video"
        @Option(help: "One line on what it is for.") var note = ""
        @Flag(help: "Replace a saved look of the same name.") var replace = false
        func run() async throws {
            let look = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).saveLook(name, from: from, note: note, replacing: replace)
            }
            try Output.emit(look, lines: ["saved look \"\(look.name)\": \(GradeField.summary(look.grade))"], json: global.json)
        }
    }

    struct Copy: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Give clips the whole grade of another one.")
        @OptionGroup var options: EditOptions
        @Argument(help: "The clip (or video) to copy from.") var from: String
        @Argument(help: "clips or ids to change.") var targets: [String]
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.copyGrade(from, targets) } }
    }

    struct Reset: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove grades.")
        @OptionGroup var options: EditOptions
        @Argument(help: "video, clips or ids.") var targets: [String]
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.resetGrade(targets) } }
    }

    struct Include: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Draw the video grade on clips. Footage has it unless excluded, photos only when included.")
        @OptionGroup var options: EditOptions
        @Flag(help: "Also change every other clip of the same file.") var sameFootage = false
        @Argument(help: "clips or ids.") var targets: [String]
        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.useVideoGrade(true, targets, sameFootage: sameFootage) }
        }
    }

    struct Exclude: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Keep the video grade off clips; their own grade stays.")
        @OptionGroup var options: EditOptions
        @Flag(help: "Also change every other clip of the same file.") var sameFootage = false
        @Argument(help: "clips or ids.") var targets: [String]
        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.useVideoGrade(false, targets, sameFootage: sameFootage) }
        }
    }

    struct Sheet: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Write a small picture to judge by: clips before and after, or one clip under every look.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "clips or ids.") var targets = ["clips"]
        @Flag(help: "Show the first target under each look.") var looks = false
        func run() async throws {
            let sheet = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).gradeSheet(targets, looks: looks)
            }
            try Output.emit(["file": sheet.url.path], lines: sheet.lines, json: global.json)
        }
    }
}
