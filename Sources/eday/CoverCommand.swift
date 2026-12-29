import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct CoverCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cover", abstract: "The frame that stands for the video before it plays.",
        discussion: """
            eday cover                 which frame it is
            eday cover set 12.4        the frame at 12.4 s; it stays on that moment when the edit changes
            eday cover export          save the picture now (eday render saves it beside the video)
            eday cover remove
            """,
        subcommands: [Show.self, Set.self, Export.self, Remove.self], defaultSubcommand: Show.self)

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Which frame is the cover.")
        @OptionGroup var options: EditOptions
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.cover() } }
    }

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Make the frame at a moment the cover.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Timeline second.") var time: Double
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.setCover(at: time) } }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Have no cover.")
        @OptionGroup var options: EditOptions
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.removeCover() } }
    }

    struct Export: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Save the cover as a picture.")
        @OptionGroup var global: GlobalOptions
        @Option(help: "A .jpg or .png file (default: renders/<id>-v<version>-cover.jpg).") var out: String?
        @Option(help: "hd (the size of the video) or 4k.") var size = ExportSize.standard.rawValue

        func validate() throws {
            guard ExportSize(rawValue: size.lowercased()) != nil else { throw ValidationError("the size is hd or 4k") }
        }

        func run() async throws {
            let size = ExportSize(rawValue: size.lowercased()) ?? .standard
            let summary = try await guarded { () async throws(PipelineError) in
                try await CoverExport().run(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths()),
                                            out: out.map(fileURL), size: size)
            }
            try Output.emit(summary, lines: summary.humanLines, json: global.json)
        }
    }
}
