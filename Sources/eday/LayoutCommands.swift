import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct LayoutCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "layout", abstract: "Set the project layout.", subcommands: [LayoutSetCommand.self])
}

struct LayoutSetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set", abstract: "ab = full-frame talking head; cutout = the person over eday background.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "ab or cutout.") var layout: String

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try BackgroundEdit(paths: paths).setLayout(layout, projectDir: ProjectResolver.resolve(explicit: global.project, paths: paths))
        }
        try Output.emit(summary, lines: summary.lines, json: global.json)
    }
}

struct BackgroundCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "background", abstract: "Set, show or clear the background behind the person (layout cutout).",
        subcommands: [BackgroundSetCommand.self, BackgroundShowCommand.self, BackgroundClearCommand.self])
}

struct BackgroundSetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set", abstract: "Use an image, a looping muted video or a looping motion template as the background.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Image file; files outside the project are copied in.") var image: String?
    @Option(help: "Video file, looped and muted; files outside the project are copied in.") var video: String?
    @Option(help: "Motion template name (see eday motion templates).") var motion: String?
    @Option(help: "Template value as key=value (repeatable; JSON values are parsed).") var param: [String] = []
    @Option(help: "Motion loop length in seconds (default 8).") var loop: Double?
    @Option(help: "Part of the image or video to show: x,y,width,height in 0–1, top-left origin.") var crop: String?

    func validate() throws {
        guard [image, video, motion].compactMap({ $0 }).count == 1 else {
            throw ValidationError("give exactly one of --image, --video or --motion")
        }
        if motion == nil, !param.isEmpty || loop != nil { throw ValidationError("--param and --loop need --motion") }
        if motion != nil, crop != nil { throw ValidationError("--crop applies to --image and --video only") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let request: BackgroundEdit.Request
            if let image {
                request = .image(path: image, crop: crop)
            } else if let video {
                request = .video(path: video, crop: crop)
            } else {
                request = .motion(template: motion ?? "", params: param,
                                  loopSeconds: loop ?? ProjectBackground.Motion.defaultLoopSeconds)
            }
            return try BackgroundEdit(paths: paths).set(request, projectDir: ProjectResolver.resolve(explicit: global.project, paths: paths))
        }
        try Output.emit(summary, lines: summary.lines, json: global.json)
    }
}

struct BackgroundShowCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Show the layout and the background.")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try BackgroundEdit(paths: paths).show(projectDir: ProjectResolver.resolve(explicit: global.project, paths: paths))
        }
        try Output.emit(summary, lines: summary.lines, json: global.json)
    }
}

struct BackgroundClearCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "clear", abstract: "Remove the background (asset files stay).")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            try BackgroundEdit(paths: paths).clear(projectDir: ProjectResolver.resolve(explicit: global.project, paths: paths))
        }
        try Output.emit(summary, lines: summary.lines, json: global.json)
    }
}
