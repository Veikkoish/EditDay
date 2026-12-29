import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct NewCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "new", abstract: "Create a project and make it active.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Project name (slugified for the folder).") var name: String
    @Option(help: "Display title.") var title: String?
    @Option(help: "ab-roll or cutout.") var layout = "ab-roll"
    @Option(help: "Shape: 9:16, 4:5, 1:1 or 16:9.") var format = "9:16"
    @Option(help: "Frames per second: 24, 25, 30, 50 or 60.") var fps = "30"
    @Option(help: "Language spoken: a code or a name (fi, Finnish), or auto (default: config speechLanguage, else English).") var language: String?
    @Option(help: "Script file to copy to script.md.") var script: String?
    @Option(name: .customLong("projects-dir"), help: "Parent folder (default: config projectsDir).") var projectsDir: String?

    func validate() throws {
        guard CanvasShape(text: format) != nil else { throw ValidationError("the format is 9:16, 4:5, 1:1 or 16:9") }
        guard FrameRate(text: fps) != nil else { throw ValidationError("the rate is 24, 25, 30, 50 or 60") }
        try validateLanguage(language)
    }

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded {
            () throws(PipelineError) in
            try NewProject(paths: paths).run(
                name: name, title: title, layout: layout, format: FormatEdit(shape: CanvasShape(text: format), rate: FrameRate(text: fps)), scriptFile: script.map(fileURL),
                projectsDir: projectsDir.map(fileURL), language: language.flatMap(SpeechLanguage.init))
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct IngestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ingest", abstract: "Add media files as sources.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Media files.") var files: [String]
    @Flag(help: "Copy instead of symlinking into media/.") var copy = false

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try await Ingest(paths: paths).run(files: files.map(fileURL), copy: copy, projectDir: dir)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct StatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Show a compact project overview.")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let summary = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            return try Status().run(projectDir: dir, paths: paths)
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct OpenCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "open", abstract: "Set the active project and open EditDay.app.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Project name (under projectsDir) or path.") var target: String?
    @Flag(name: .customLong("no-launch"), help: "Do not launch EditDay.app.") var noLaunch = false

    func run() async throws {
        let paths = EditDayPaths()
        var summary = try await guarded { () throws(PipelineError) in
            try OpenProject(paths: paths).run(nameOrPath: target ?? global.project)
        }
        if !noLaunch, summary.appPath != nil {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", summary.appPath ?? "EditDay", summary.path]
            if (try? process.run()) != nil { summary.launched = true }
        }
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
    }
}

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "doctor", abstract: "Check tools, keys, disk and setup.")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let summary = Doctor.live(paths: paths).run()
        try Output.emit(summary, lines: summary.humanLines, json: global.json)
        if summary.level == .fail {
            FileHandle.standardError.write(Data("eday: required tool missing (ffmpeg/ffprobe)\n".utf8))
            throw ExitCode(3)
        }
    }
}
