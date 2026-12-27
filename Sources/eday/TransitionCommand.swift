import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct TransitionCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transition", abstract: "Transitions between V1 clips. Plain cuts are the default.",
        discussion: """
            eday transition list                                 the joins, and what is there
            eday transition set V1:c3 --kind dissolve            into clip c3 from the one before it
            eday transition set V1:c3 --seconds 0.8              change one that is there
            eday transition set V1:c3 --kind dip --color #FFFFFF
            eday transition set V1:c3 --kind slide --direction up
            eday transition set --all --kind dissolve            every join, one undo step
            eday transition remove V1:c3                         (or --all) back to a plain cut
            Nothing on the timeline moves. Sound stays a hard cut. Footage that was cut away is never shown.
            """,
        subcommands: [List.self, Set.self, Remove.self], defaultSubcommand: List.self)

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "The joins on V1 and their transitions.")
        @OptionGroup var global: GlobalOptions

        func run() async throws {
            let report = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).transitions()
            }
            try Output.emit(report, lines: report.humanLines, json: global.json)
        }
    }

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add or change transitions.")
        @OptionGroup var options: EditOptions
        @OptionGroup var joins: Joins
        @Option(help: "dissolve (default), dip, slide, zoom or whip.") var kind: String?
        @Option(help: "Length, 0.1–2. Shorter where the clips are short.") var seconds: Double?
        @Option(help: "For dip, #RRGGBB. Default black.") var color: String?
        @Option(help: "For slide and whip, the way the pictures move: left (default), right, up or down.") var direction: String?

        func run() async throws {
            var way: TransitionDirection?
            if let direction {
                way = TransitionDirection(rawValue: direction)
                guard way != nil else { throw ValidationError("--direction is left, right, up or down") }
            }
            let change = TransitionChange(kind: kind.map(TransitionKind.init(rawValue:)), seconds: seconds, color: color, direction: way)
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.setTransitions(joins.clips, change) }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Back to plain cuts.")
        @OptionGroup var options: EditOptions
        @OptionGroup var joins: Joins

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.removeTransitions(joins.clips) }
        }
    }

    struct Joins: ParsableArguments {
        @Argument(help: "The clips the transitions lead into, e.g. V1:c3.") var clips: [String] = []
        @Flag(help: "Every join.") var all = false

        func validate() throws {
            guard clips.isEmpty == all else { throw ValidationError("name the clips (V1:c3) or give --all") }
        }
    }
}
