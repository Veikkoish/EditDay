import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct StabilizeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stabilize", abstract: "Steady shaky video clips. The recording itself is never changed.",
        discussion: """
            eday stabilize V1:c3 c7                    smooth the camera in both clips (one undo step)
            eday stabilize c7 --strength 0.8           stronger, and it may crop more
            eday stabilize c7 --hold                   as if on a tripod, for a camera meant to stand still
            eday stabilize c7 --off                    as recorded
            """)
    @OptionGroup var options: EditOptions
    @Argument(help: "Clip ids: overlays, or V1:c3.") var ids: [String]
    @Option(help: "0 (fine shaking only) to 1 (slow swaying too). Default 0.5.") var strength: Double?
    @Flag(help: "Hold the camera still.") var hold = false
    @Option(help: "Hold it as it stands at this timeline second (default: the middle of the clip).") var holdAt: Double?
    @Flag(help: "Smooth the camera instead of holding it.") var smooth = false
    @Flag(help: "Turn it off.") var off = false

    func validate() throws {
        guard !off || strength == nil && !hold && holdAt == nil && !smooth else { throw ValidationError("--off goes alone") }
        guard !smooth || !hold && holdAt == nil else { throw ValidationError("give --smooth or --hold") }
    }

    func run() async throws {
        var changes: [StabilizationChange] = off ? [.off] : strength.map { [.strength($0)] } ?? []
        if hold || holdAt != nil { changes.append(.hold(holdAt)) }
        // A clip that has a strength already keeps it.
        if smooth || changes.isEmpty { changes.append(.smooth) }
        let wanted = changes, live = isatty(STDERR_FILENO) == 1
        let say = { @Sendable (text: String) in if live { FileHandle.standardError.write(Data("\r\u{1B}[K\(text)".utf8)) } }
        try await AgentCommand.run(options) { edits throws(PipelineError) in
            defer { say("") }
            return try await edits.stabilize(ids, wanted) { done in say("Measuring the camera \(Int(done * 100)) %") }
        }
    }
}
