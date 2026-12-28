import ArgumentParser
import EditDayCore
import EditDayPipeline

struct FitCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fit", abstract: "Show wide recordings whole, with a blurred copy of the picture around them if wanted.",
        discussion: """
            eday fit V1:c3                     all of this clip's picture, black around it
            eday fit --all --blur              every clip of another shape than the video, a blurred copy around it (one undo step)
            eday fit --all --strength 0.8      more blurred
            eday fit --all --no-blur           black around it again
            eday fit --all --off               fills the frame again, which crops the sides
            A clip that is fitted does not follow a face (eday reframe). Around a smaller clip: eday set V1:c3 blur=0.5.
            """)
    @OptionGroup var options: EditOptions
    @Argument(help: "Clips on V1, e.g. V1:c3.") var clips: [String] = []
    @Flag(help: "Every clip on V1.") var all = false
    @Flag(help: "Fill the frame again.") var off = false
    @Flag(inversion: .prefixedNo, help: "A blurred, slightly darker copy of the picture around it.") var blur: Bool?
    @Option(help: "How blurred, 0.1–1. Default 0.5.") var strength: Double?

    func validate() throws {
        guard clips.isEmpty == all else { throw ValidationError("name the clips (V1:c3) or give --all") }
        guard strength == nil || blur != false, !off || (blur != true && strength == nil) else { throw ValidationError("choose one of them") }
        guard strength.map(ClipBackdrop.range.contains) ?? true else { throw ValidationError("--strength is 0.1–1") }
    }

    func run() async throws {
        let blur = blur == false ? 0 : strength ?? (blur == true ? ClipBackdrop.defaultStrength : nil)
        try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.fit(clips, !off, blur: blur) }
    }
}
