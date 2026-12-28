import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct RampCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ramp", abstract: "Speed ramps: speed that changes inside a V1 clip.",
        discussion: """
            eday ramp set V1:c3 --preset slow-middle         also ease-in, ease-out, fast-middle
            eday ramp set V1:c3 --points 4:1,5:0.5,7:0.5,8:1 at timeline second 4 as fast as the clip, at 5 half as fast, …
            eday ramp remove V1:c3
            The speed changes smoothly from point to point (0.25–8 times the clip's own). Sound keeps its pitch, and words, marks
            and everything later follow. Point times are timeline seconds before the change.
            """,
        subcommands: [Set.self, Remove.self])

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Let the speed change.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Clips on V1, e.g. V1:c3.") var clips: [String]
        @Option(help: "ease-in, ease-out, slow-middle or fast-middle.") var preset: String?
        @Option(help: "second:speed,second:speed,… for one clip.") var points: String?

        func validate() throws {
            guard (preset == nil) != (points == nil) else { throw ValidationError("give --preset or --points") }
            if preset != nil, chosen == nil { throw ValidationError("--preset is ease-in, ease-out, slow-middle or fast-middle") }
            if points != nil, parsed == nil || clips.count != 1 { throw ValidationError("--points is second:speed,second:speed,… for one clip") }
        }

        private var chosen: SpeedRampPreset? {
            switch preset {
            case "ease-in": .easeIn
            case "ease-out": .easeOut
            case "slow-middle": .slowMiddle
            case "fast-middle": .fastMiddle
            default: nil
            }
        }
        private var parsed: [(time: Double, speed: Double)]? {
            let list = (points ?? "").split(separator: ",").map { $0.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) } }
            let pairs = list.compactMap { pair in pair.count == 2 ? pair[0].flatMap { time in pair[1].map { (time: time, speed: $0) } } : nil }
            return pairs.isEmpty || pairs.count != list.count ? nil : pairs
        }

        func run() async throws {
            let (preset, points) = (chosen, parsed)
            try await AgentCommand.run(options) { edits throws(PipelineError) in
                if let points { return try await edits.ramp(clips[0], points: points) }
                return try await edits.ramp(clips, preset)
            }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Back to one speed.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Clips on V1, e.g. V1:c3.") var clips: [String]

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.ramp(clips, nil) }
        }
    }
}
