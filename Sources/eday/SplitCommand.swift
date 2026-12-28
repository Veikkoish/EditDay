import ArgumentParser
import EditDayCore
import EditDayPipeline

struct SplitCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "split", abstract: "Split screen: an overlay in one part of the picture, the speaker in the other.",
        discussion: """
            eday split c3 top                  c3 in the top half, the speaker in the bottom half, for as long as c3 shows
            eday split c3 bottom --share 0.4   c3 gets 40 % of the height, the speaker 60 %
            eday split c3 top --gap 0.01       a thin line between them, in the layout's background color
            eday split c3 --off                c3 covers the whole picture again
            The speaker's face stays in its part, and captions sit on the seam between top and bottom. left and right are for wide videos.
            """)
    @OptionGroup var options: EditOptions
    @Argument(help: "The photo, video or graphic (eday timeline).") var id: String
    @Argument(help: "Its part: top, bottom, left or right.") var side: String?
    @Option(help: "How much of the picture it gets, 0.2–0.8. Default 0.5.") var share: Double?
    @Option(help: "Room between the two, 0–0.05. Default 0.") var gap: Double?
    @Flag(help: "The whole picture again.") var off = false

    func validate() throws {
        guard (side == nil) == off else { throw ValidationError("give top, bottom, left or right, or --off") }
        guard side.map({ SplitSide(rawValue: $0) != nil }) ?? true else { throw ValidationError("the side is top, bottom, left or right") }
        guard !off || (share == nil && gap == nil) else { throw ValidationError("choose one of them") }
        guard share.map(SplitSettings.shares.contains) ?? true else { throw ValidationError("--share is 0.2–0.8") }
        guard gap.map(SplitSettings.gaps.contains) ?? true else { throw ValidationError("--gap is 0–0.05") }
    }

    func run() async throws {
        try await AgentCommand.run(options) { edits throws(PipelineError) in
            try await edits.split(id, side.flatMap(SplitSide.init), share: share, gap: gap) { LiveLine.say("Finding faces \(Int($0 * 100)) %") }
        }
    }
}
