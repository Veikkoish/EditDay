import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct RoughcutCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "roughcut", abstract: "Cut silences, head/tail and retakes from the transcript.")
    @OptionGroup var global: GlobalOptions
    @Flag(name: .customLong("dry-run"), help: "Show the plan without writing cuts.") var dryRun = false

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await AgentActivity.during("roughcut", directory: dir) { () async throws(PipelineError) in
                return try await PlanRoughcut(paths: paths).run(dryRun: dryRun, projectDir: dir)
            }
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct RenderCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "render", abstract: "Render the project to renders/<id>-v<version>.mp4.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Audio mix for youtube, instagram or tiktok. Defaults to tracks cleared for all three.") var platform: String?
    @Flag(help: "Small H.264 fast path (540×960 for 9:16).") var preview = false
    @Option(help: "hd (the project's size, default) or 4k (twice that: 2160×3840 for 9:16). 4k gets its own file and is not what eday publish uploads.") var size = "hd"
    @Flag(name: .customLong("no-captions"), help: "Leave the captions out of the picture.") var noCaptions = false
    @Flag(help: "Also save the captions beside the video as .srt.") var subtitles = false
    @Option(help: "Output file (default: renders/<id>-v<version>[-preview].mp4).") var out: String?

    func validate() throws {
        guard let size = ExportSize(rawValue: size.lowercased()) else { throw ValidationError("the size is hd or 4k") }
        guard !preview || size == .standard else { throw ValidationError("--preview has one size") }
    }

    func run() async throws {
        let paths = EditDayPaths(), size = ExportSize(rawValue: size.lowercased()) ?? .standard
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await AgentActivity.during("export", directory: dir) { () async throws(PipelineError) in
                return try await RenderProject(paths: paths).run(preview: preview, out: out.map(fileURL), projectDir: dir, platform: platform,
                                                                  captions: !noCaptions, subtitles: subtitles, size: size)
            }
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct SheetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "sheet", abstract: "4×4 contact sheet of a render between two times.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Start, seconds.") var from: Double
    @Argument(help: "End, seconds.") var to: Double
    @Option(help: "Render file (default: the latest in renders/).") var render: String?

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await ContactSheet(paths: paths).run(from: from, to: to, render: render.map(fileURL), projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}
