import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct AudioCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audio", abstract: "Add, mix, find and extract sound.",
        discussion: """
            eday audio duck --by 12                       music goes down 12 dB while somebody speaks (every track that is no voice)
            eday audio duck <id> --off                    no longer
            eday audio volume <id> 0=-20 3=-20 4.5=0      volume points: timeline seconds = dB; 3=off removes one, --clear all
            eday audio voice <id> on                      this track is speech, so ducked music goes down under it
            eday audio enhance --amount 50                clearer, more even speech; --off for the voice as recorded
            Levels, fades and mute are in eday audio mix.
            """,
        subcommands: [Add.self, Mix.self, Duck.self, Volume.self, Voice.self, Enhance.self, Sounds.self, Extract.self])

    struct Duck: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Turn music down while somebody speaks.",
            discussion: "Speech is where the transcript's words play on the timeline, and every voice-over clip. It follows later edits.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Audio track ids. None = every track that is not a voice.") var tracks: [String] = []
        @Option(help: "How much lower, 1–40 dB. Default 12.") var by: Double?
        @Flag(help: "No longer.") var off = false

        func validate() throws {
            guard by == nil || !off else { throw ValidationError("give --by or --off") }
        }

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in
                try await edits.duck(tracks, by: off ? nil : by ?? AudioDuck.standard)
            }
        }
    }

    struct Volume: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change the volume of a track over time.",
            discussion: "Between two points it changes evenly, on top of the track's level. Points belong to the sound and move with it.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Audio track id.") var track: String
        @Argument(help: "seconds=dB (−60 to 0) or seconds=off, timeline seconds.") var points: [String] = []
        @Flag(help: "Remove the points that are there first.") var clear = false

        func validate() throws {
            guard clear || !points.isEmpty else { throw ValidationError("give points such as 4.5=-18, or --clear") }
        }

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in
                var list: [VolumePoint] = []
                for point in points { list.append(try VolumePoint(point)) }
                return try await edits.setVolume(track, list, clear: clear)
            }
        }
    }

    struct Voice: AsyncParsableCommand {
        enum State: String, ExpressibleByArgument, CaseIterable { case on, off }
        static let configuration = CommandConfiguration(abstract: "Say whether a track is somebody speaking.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Audio track id.") var track: String
        @Argument(help: "on or off.") var state: State

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.setVoice(track, state == .on) }
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Copy an audio file onto its own track.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Audio file.") var file: String
        @Option(help: "Source id of a camera clip to align a separate mic recording to.") var reference: String?
        @Option(help: "Start, timeline seconds.") var at: Double?

        func validate() throws {
            guard reference == nil || at == nil else { throw ValidationError("--reference sets the timing; drop --at") }
        }

        func run() async throws {
            try await AgentCommand.run(options) { edits throws(PipelineError) in
                try await edits.importAudio(fileURL(file), reference: reference, at: at)
            }
        }
    }

    struct Mix: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the audio mix as JSON, or replace it with --set.")
        @OptionGroup var options: EditOptions
        @Option(help: "The whole edited mix, as JSON or @file.") var set: String?

        func run() async throws {
            if let set {
                let value = try AgentCommand.json(set)
                try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.setMix(value) }
                return
            }
            let mix = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: options.global.project, paths: EditDayPaths())).mix()
            }
            try Output.emit(mix, lines: [], json: true)
        }
    }

    struct Sounds: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List distinct sounds, in seconds of the media (toneHz marks chimes and beeps).")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Clip id (V1:c3 for a clip on V1), audio track id or project-relative file.") var source: String

        func run() async throws {
            let sounds = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).findSounds(in: source)
            }
            let lines = sounds.map { s in
                String(format: "%.2f–%.2f s  %.0f dB", s.start, s.end, s.peakDB) + (s.toneHz.map { String(format: "  tone %.0f Hz", $0) } ?? "")
            }
            try Output.emit(sounds, lines: lines.isEmpty ? ["no distinct sounds"] : lines, json: global.json)
        }
    }

    struct Extract: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Put a clip's or file's sound on its own track.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Clip id (V1:c3 for a clip on V1), audio track id or project-relative file.") var source: String
        @Option(help: "Start in the media, seconds.") var from: Double?
        @Option(help: "End in the media, seconds.") var to: Double?
        @Option(help: "Start on the timeline, seconds.") var at: Double?
        @Flag(help: "Remove rumble and noise.") var clean = false
        @Flag(help: "Raise to a healthy level.") var boost = false

        func validate() throws {
            guard (from == nil) == (to == nil) else { throw ValidationError("give both --from and --to") }
            if let from, let to { guard from >= 0, to > from else { throw ValidationError("--to must be after --from") } }
        }

        func run() async throws {
            var range: ClosedRange<Double>?
            if let from, let to { range = from...to }
            let settings = AudioExtractionOptions(range: range, at: at, clean: clean, normalize: boost)
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.extractAudio(from: source, options: settings) }
        }
    }
}
