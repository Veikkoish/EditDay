import ArgumentParser
import Foundation

@main
struct FB: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fb",
        abstract: "EditDay command-line tool.",
        subcommands: [NewCommand.self, IngestCommand.self, StatusCommand.self, OpenCommand.self, DoctorCommand.self,
            TranscribeCommand.self, ScriptCommand.self, CaptionsCommand.self, TranscriptCommand.self, EvalCommand.self,
            UsageCommand.self,
        ]
    )
}
