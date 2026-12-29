import ArgumentParser
import EditDayPipeline

extension AudioCommand {
    struct Enhance: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Make every voice clearer and more even.",
            discussion: "Less rumble and boom, more clarity, smaller jumps in level, as loud as before. For the camera, linked microphones and voice-overs, not for music.")
        @OptionGroup var options: EditOptions
        @Option(help: "Percent, 1–100. Default 50.") var amount: Double?
        @Flag(help: "The voice as recorded.") var off = false

        func validate() throws {
            guard amount == nil || !off else { throw ValidationError("give --amount or --off") }
        }

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.enhanceVoice(percent: amount, off: off) }
        }
    }
}
