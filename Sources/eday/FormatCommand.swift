import ArgumentParser
import EditDayCore
import EditDayPipeline

struct FormatCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "format", abstract: "The shape (9:16, 4:5, 1:1, 16:9) and frame rate (24, 25, 30, 50, 60) of the video.",
        discussion: """
            eday format                        what it is now
            eday format 1:1 --dry-run          what would change
            eday format 1:1                    change it (one undo step)
            eday format --fps 60               another frame rate; both can go together
            Nothing moves in time. Overlays keep their place in the picture, graphics are drawn again, crops and split screens are
            adapted. A custom page that does not read edHost.safeBox keeps its shape and is fitted into the picture.
            """)
    @OptionGroup var options: EditOptions
    @Argument(help: "9:16, 4:5, 1:1 or 16:9.") var shape: String?
    @Option(help: "24, 25, 30 (default), 50 or 60.") var fps: String?
    @Flag(name: .customLong("dry-run"), help: "Only say what would change.") var dryRun = false

    func validate() throws {
        if let shape, CanvasShape(text: shape) == nil { throw ValidationError("the shape is 9:16, 4:5, 1:1 or 16:9") }
        if let fps, FrameRate(text: fps) == nil { throw ValidationError("the rate is 24, 25, 30, 50 or 60") }
        guard shape != nil || fps != nil || !dryRun else { throw ValidationError("--dry-run needs a shape or --fps") }
    }

    func run() async throws {
        let say = LiveLine.say
        try await AgentCommand.run(options) { edits throws(PipelineError) in
            defer { say("") }
            let edit = FormatEdit(shape: shape.flatMap(CanvasShape.init(text:)), rate: fps.flatMap(FrameRate.init(text:)))
            guard edit != FormatEdit() else { return try await edits.format() }
            return try await edits.format(edit, dryRun: dryRun) { say("\($0) \(Int($1 * 100)) %") }
        }
    }
}
