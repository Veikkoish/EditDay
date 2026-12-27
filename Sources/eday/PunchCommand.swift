import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct PunchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "punch", abstract: "Punch-ins: show V1 clips a little closer, so that jump cuts look meant.",
        discussion: """
            eday punch list                               what is closer, and the jump cuts that are not covered
            eday punch alternate --all                    every other jump cut of a recording, 1.12 times as close
            eday punch alternate --all --scale 1.2        stronger; run it again after cutting
            eday punch set V1:c3 --scale 1.15             just this clip
            eday punch remove --all                       (or V1:c3) as recorded again
            The face stays where it is, and the picture stands still. Clips with zoom keyframes are left alone. Never closer than
            the recording is sharp enough for. Each command is one undo step.
            """,
        subcommands: [List.self, Alternate.self, Set.self, Remove.self], defaultSubcommand: List.self)

    struct Clips: ParsableArguments {
        @Argument(help: "Clips on V1, e.g. V1:c3.") var clips: [String] = []
        @Flag(help: "Every clip on V1.") var all = false

        func validate() throws {
            guard clips.isEmpty == all else { throw ValidationError("name the clips (V1:c3) or give --all") }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "The punch-ins, and jump cuts without one.")
        @OptionGroup var global: GlobalOptions

        func run() async throws {
            let report = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).punchIns()
            }
            try Output.emit(report, lines: report.humanLines, json: global.json)
        }
    }

    struct Alternate: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Go closer on every other jump cut.")
        @OptionGroup var options: EditOptions
        @OptionGroup var clips: Clips
        @Option(help: "1.05–1.5. Default 1.12.") var scale: Double?

        func run() async throws { try await PunchCommand.change(options, clips, .alternate(scale)) }
    }

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show clips closer.")
        @OptionGroup var options: EditOptions
        @OptionGroup var clips: Clips
        @Option(help: "1.05–1.5. Default 1.12.") var scale: Double?

        func run() async throws { try await PunchCommand.change(options, clips, .set(scale)) }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show clips as recorded again.")
        @OptionGroup var options: EditOptions
        @OptionGroup var clips: Clips

        func run() async throws { try await PunchCommand.change(options, clips, .off) }
    }

    private static func change(_ options: EditOptions, _ clips: Clips, _ change: PunchInChange) async throws {
        try await AgentCommand.run(options) { edits throws(PipelineError) in
            defer { LiveLine.say("") }
            return try await edits.punchIn(clips.clips, change) { done in LiveLine.say("Finding faces \(Int(done * 100)) %") }
        }
    }
}
