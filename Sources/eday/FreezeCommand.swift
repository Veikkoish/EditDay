import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct FreezeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "freeze", abstract: "Freeze frames: hold one picture on V1 for a while.",
        discussion: """
            eday freeze at 12.4 --seconds 2        the picture at 12.4 s, there; the clip is divided
            eday freeze end V1:c3 --seconds 1.5    the last picture of clip c3, after it
            eday freeze set V1:c5 --seconds 3      how long a freeze frame lasts
            eday freeze remove V1:c5
            It is silent (music goes on) and looks like the clip it comes from. Everything later moves along.
            """,
        subcommands: [At.self, End.self, Set.self, Remove.self])

    struct At: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Hold the picture shown at a moment.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Timeline second.") var time: Double
        @Option(help: "How long, 0.1–120.") var seconds: Double = FreezeFrame.defaultSeconds

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.freeze(.at(time), seconds: seconds) }
        }
    }

    struct End: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Hold the last picture of a clip.")
        @OptionGroup var options: EditOptions
        @Argument(help: "A clip on V1, e.g. V1:c3.") var clip: String
        @Option(help: "How long, 0.1–120.") var seconds: Double = FreezeFrame.defaultSeconds

        func run() async throws {
            guard clip.hasPrefix("V1:") else { throw ValidationError("name a clip on V1, e.g. V1:c3") }
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.freeze(.end(of: String(clip.dropFirst(3))), seconds: seconds) }
        }
    }

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Make a freeze frame longer or shorter.")
        @OptionGroup var options: EditOptions
        @Argument(help: "The freeze frame, e.g. V1:c5.") var clip: String
        @Option(help: "How long, 0.1–120.") var seconds: Double

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.setFreeze(clip, seconds: seconds) }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take a freeze frame out again.")
        @OptionGroup var options: EditOptions
        @Argument(help: "The freeze frame, e.g. V1:c5.") var clip: String

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.removeFreeze(clip) }
        }
    }
}
