import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct CutawayCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cutaway", abstract: "Add, list or remove cutaways.",
        subcommands: [CutawayAddCommand.self, CutawayListCommand.self, CutawayRemoveCommand.self])
}

struct CutawayAddCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add", abstract: "Show a photo or a muted clip over a range of words. Files outside the project are copied in.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "First word index (see eday transcript).") var startWord: Int
    @Option(help: "Last word index, inclusive.") var endWord: Int
    @Option(help: "Image or video file (project-relative or any path).") var asset: String
    @Option(help: "photo or video (default: from the file extension).") var kind: String?
    @Option(help: "Photo motion: slow-push.") var motion: String?
    @Option(name: .customLong("in"), help: "Start offset in the video, seconds.") var assetIn: Double?

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try CutawayEdit(paths: paths).add(
                .init(startWord: startWord, endWord: endWord, asset: asset, kind: kind, motion: motion, assetIn: assetIn),
                projectDir: dir)
        }
        try Output.emit(summary, lines: summary.lines, json: global.json)
    }
}

struct CutawayListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list", abstract: "List cutaways with their output times, and any the render will skip.")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try CutawayList().run(projectDir: ProjectResolver.resolve(explicit: global.project, paths: paths))
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct CutawayRemoveCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a cutaway (the asset file stays).")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Cutaway id, e.g. c1.") var id: String

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try CutawayEdit(paths: paths).remove(id: id, projectDir: ProjectResolver.resolve(explicit: global.project, paths: paths))
        }
        try Output.emit(summary, lines: summary.lines, json: global.json)
    }
}

struct CutawaysCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cutaways", abstract: "Suggest cutaways.", subcommands: [CutawaysSuggestCommand.self])
}

struct CutawaysSuggestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "suggest", abstract: "Suggest word ranges from [broll: …] script markers, inbox file names and indexed footage.")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try await CutawaySuggest(paths: paths).run(projectDir: ProjectResolver.resolve(explicit: global.project, paths: paths))
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}
