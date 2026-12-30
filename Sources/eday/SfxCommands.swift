import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct SfxCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sfx", abstract: "Find sound effects and put them on their moments.",
        discussion: """
            Kinds:
            \(SoundEffectKind.allCases.map { "  \($0.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0))\($0.use)" }.joined(separator: "\n"))

            Your own files in ~/Movies/sfx come first. Others are free CC0 sounds from the web (no key, no credit needed) and are
            kept in that folder. Each is trimmed, set under the voice and moves with its footage. Levels: eday audio mix.
            """,
        subcommands: [Search.self, Add.self, Suggest.self])

    struct Search: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List sounds for a kind or a few words; the numbers are for eday sfx add.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "A kind (whoosh) or short words (paper tear).") var query: String
        @Option(help: "Results to return (1–30).") var limit = 12
        @Flag(help: "Only your own folder, nothing from the web.") var local = false

        func run() async throws {
            let paths = EditDayPaths()
            let summary = try await guarded { () throws(PipelineError) in
                let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
                return try await SoundEffects(paths: paths).search(query, web: !local, limit: limit, projectDir: dir)
            }
            try Output.emit(summary, lines: summary.humanLines, json: global.json)
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Put one sound effect on the timeline.",
            discussion: "--at is where it lands: the start of a click, the loudest point of a whoosh or riser.")
        @OptionGroup var options: EditOptions
        @Argument(help: "A kind (whoosh), a number from eday sfx search, or words.") var sound: String
        @Option(help: "Where it lands, timeline seconds.") var at: Double
        @Option(name: .customLong("as"), help: "Use it as this kind.") var kind: String?
        @Option(help: "Level in dB, −60 to 0. Default: under the voice.") var gain: Double?

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in
                try await edits.addSoundEffect(sound, at: at, as: kind, gainDB: gain)
            }
        }
    }

    struct Suggest: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List moments that could have a sound effect; --apply adds them as one undo step.",
            discussion: "It sees text, graphics, B-roll, marks, zooms and transitions. A riser before a reveal or a hit on a statement needs the words: eday sfx add.")
        @OptionGroup var options: EditOptions
        @Option(help: "Only these kinds, separated by commas.") var only: String?
        @Flag(help: "Add them.") var apply = false

        func run() async throws {
            var kinds: Set<SoundEffectKind> = []
            for name in only?.split(separator: ",") ?? [] {
                guard let kind = SoundEffectKind(named: String(name)) else { throw ValidationError("no kind '\(name)' (see eday sfx --help)") }
                kinds.insert(kind)
            }
            let chosen = kinds
            if apply {
                return try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.applySoundEffectPlan(only: chosen) }
            }
            let plan = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: options.global.project, paths: EditDayPaths()), atVersion: options.atVersion)
                    .soundEffectPlan(only: chosen)
            }
            try Output.emit(plan, lines: plan.humanLines, json: options.global.json)
        }
    }
}
