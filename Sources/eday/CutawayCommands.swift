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
        commandName: "add", abstract: "Show a photo or a muted clip over a range of words or at a time. Files outside the project are copied in.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "First word index (see eday transcript).") var startWord: Int?
    @Option(help: "Last word index, inclusive.") var endWord: Int?
    @Option(help: "Start in timeline seconds, instead of words.") var at: Double?
    @Option(help: "Seconds shown, with --at.") var duration: Double?
    @Option(help: "G1, G2 or V2…V9, with --at.") var lane = "G1"
    @Option(help: "Name on the timeline, with --at.") var name: String?
    @Option(help: "Image or video file (project-relative or any path).") var asset: String
    @Option(help: "photo or video (default: from the file extension).") var kind: String?
    @Option(help: "Photo motion: slow-push.") var motion: String?
    @Option(name: .customLong("in"), help: "Start offset in the video, seconds.") var assetIn: Double?

    func validate() throws {
        guard (at != nil) != (startWord != nil && endWord != nil) else {
            throw ValidationError("give --start-word and --end-word, or --at")
        }
        guard at != nil || (duration == nil && name == nil && lane == "G1") else {
            throw ValidationError("--duration, --lane and --name go with --at")
        }
        guard at == nil || (motion == nil && kind == nil) else { throw ValidationError("--motion and --kind go with words") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        if let at {
            guard let track = Cutaway.lane(named: lane) else { throw ValidationError("--lane must be G1, G2 or V2…V9") }
            try await AgentCommand.run(global) { edits throws(PipelineError) in
                let file = try CutawayEdit(paths: paths).locate(asset, projectDir: edits.projectDir)
                return try await edits.addCutaway(file: file, at: at, lane: track, mediaIn: assetIn ?? 0, duration: duration, name: name)
            }
            return
        }
        guard let startWord, let endWord else { return }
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
