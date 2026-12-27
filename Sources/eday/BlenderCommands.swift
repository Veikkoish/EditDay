import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct BlenderCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "blender", abstract: "Find Blender models and render shots of them into the project.",
        subcommands: [BlenderFindCommand.self, BlenderInspectCommand.self, BlenderStillCommand.self, BlenderAddCommand.self,
                      BlenderRenderCommand.self, BlenderFrameCommand.self, BlenderRunCommand.self, BlenderMakeCommand.self, BlenderEditCommand.self, BlenderGCCommand.self])

    static func shots(_ global: GlobalOptions) throws(PipelineError) -> BlenderShots {
        let paths = EditDayPaths()
        return BlenderShots(projectDir: try ProjectResolver.resolve(explicit: global.project, paths: paths), paths: paths)
    }

    /// Runs `body` with progress on stderr: one live line for a person watching, gone before the result or an error is
    /// printed. An agent reads only the summary, but is told when another render makes it wait.
    static func watched<T>(_ global: GlobalOptions, _ body: (BlenderShots, @escaping BlenderShots.Progress) async throws(PipelineError) -> T) async throws -> T {
        let live = isatty(STDERR_FILENO) == 1
        let say = { @Sendable (text: String) in FileHandle.standardError.write(Data(text.utf8)) }
        return try await guarded { () async throws(PipelineError) in
            defer { if live { say("\r\u{1B}[K") } }
            return try await body(try shots(global)) { step, fraction in
                if live { say("\r\u{1B}[K\(step.title)\(fraction > 0 ? " \(Int(fraction * 100)) %" : "…")") } else if step == .waiting { say("\(step.title)\n") }
            }
        }
    }
}

struct BlenderFindCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "find", abstract: "Models that fit a name: this project's, recently opened ones, then the Desktop.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Product or file name; nothing lists the most recent files.") var name: [String] = []

    func run() async throws {
        let result = try await guarded { () throws(PipelineError) in try BlenderCommand.shots(global).find(name.joined(separator: " ")) }
        try Output.emit(result, lines: result.humanLines, json: global.json)
    }
}

struct BlenderInspectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "inspect", abstract: "Scenes, parts, cameras, animation and materials of a model.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Path, or a name that fits one file.") var file: String

    func run() async throws {
        let (path, report) = try await BlenderCommand.watched(global) { (shots, progress) async throws(PipelineError) in try await shots.inspect(file, progress: progress) }
        try Output.emit(report, lines: [path] + report.humanLines, json: global.json)
    }
}

/// What to show and how, shared by stills and shots.
struct BlenderShotOptions: ParsableArguments {
    @Argument(help: "Path of the .blend, or a name that fits one file.") var file: String
    @Option(help: "Object or collection to frame. Repeatable; default: everything but the floor.") var subject: [String] = []
    @Option(help: "orbit (default), push, slide, explode, buildup, file (its own camera and animation) or custom.") var shot = "orbit"
    @Option(name: .customLong("set"), help: "Setting as key=value, e.g. azimuth=35, turn=60, material=Coils=copper. Repeatable.") var settings: [String] = []
    @Option(help: "Scene name (default: the active scene).") var scene: String?
    @Option(help: "Python file that animates a custom shot.") var script: String?
    @Option(help: "studio (the house look, default) or file (the file's own).") var look = "studio"
    @Option(help: "dark (default), transparent or file.") var background = "dark"
    @Option(help: "Saved copy of the open file, when it has unsaved changes.") var copy: String?
    @Option(help: "Name on the timeline and in the library.") var name: String?

    func request(_ placement: BlenderPlacement) -> BlenderShots.AddRequest {
        var r = BlenderShots.AddRequest(file: file, placement: placement)
        r.subject = subject; r.shot = shot; r.settings = settings; r.scene = scene; r.script = script
        r.look = look; r.background = background; r.copy = copy; r.name = name
        return r
    }
}

struct BlenderStillCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "still", abstract: "One labelled sheet of stills, for choosing camera and light. Changes nothing in the project.")
    @OptionGroup var global: GlobalOptions
    @OptionGroup var options: BlenderShotOptions
    @Option(help: "angles (default), light, or view (start, middle and end of the shot).") var kind = "angles"
    @Option(help: "Length of the shot, for view.") var duration = 5.0

    func run() async throws {
        guard let kind = BlenderShots.StillKind(rawValue: kind) else { throw ValidationError("--kind is angles, light or view") }
        let result = try await BlenderCommand.watched(global) { (shots, progress) async throws(PipelineError) in
            try await shots.still(options.request(.library(seconds: duration)), kind: kind, progress: progress)
        }
        try Output.emit(result, lines: result.lines, json: global.json)
    }
}

struct BlenderAddCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add", abstract: "Render a shot of a model as a draft and put it in the library and on the timeline.",
        discussion: "Settings for --set:\n" + BlenderShotSettings.help.map { "  " + $0 }.joined(separator: "\n"))
    @OptionGroup var edit: EditOptions
    @OptionGroup var options: BlenderShotOptions
    @Option(help: "First word index (see eday transcript).") var startWord: Int?
    @Option(help: "Last word index, inclusive; or give --duration.") var endWord: Int?
    @Option(help: "Start in timeline seconds, instead of words.") var at: Double?
    @Option(help: "Seconds. Without words or --at the shot only goes in the library.") var duration: Double?
    @Option(help: "V2 (default), G1 or G2.") var lane: String?
    @Option(help: "draft (default), clay, medium or final.") var quality = "draft"

    func placement() throws -> BlenderPlacement {
        switch (startWord, endWord, at, duration) {
        case (let a?, let b?, nil, nil):
            guard a <= b else { throw ValidationError("--start-word comes after --end-word") }
            return .words(a...b)
        case (let a?, nil, nil, let d?): return .word(a, seconds: d)
        case (nil, nil, let t?, let d?): return .time(t, seconds: d)
        case (nil, nil, nil, let d?): return .library(seconds: d)
        default: throw ValidationError("give --start-word with --end-word or --duration, or --at with --duration, or only --duration for the library")
        }
    }

    func run() async throws {
        var request = options.request(try placement())
        request.quality = quality
        if let lane {
            guard let number = Cutaway.lane(named: lane) else { throw ValidationError("--lane must be V2, G1 or G2") }
            request.lane = number
        }
        let ready = request, version = edit.atVersion
        let result = try await BlenderCommand.watched(edit.global) { (shots, progress) async throws(PipelineError) in
            try await shots.add(ready, atVersion: version, progress: progress)
        }
        try Output.emit(result, lines: result.lines, json: edit.global.json)
    }
}

struct BlenderRenderCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "render", abstract: "Render a shot again, changed or better, and put it in place of the old render.",
        discussion: "Only what you give changes. A changed picture is a draft again unless you give --quality.")
    @OptionGroup var edit: EditOptions
    @Argument(help: "Source or clip id (see eday timeline).") var id: String
    @Option(name: .customLong("set"), help: "Setting as key=value; an empty value removes it. Repeatable.") var settings: [String] = []
    @Option(help: "Object or collection to frame. Repeatable.") var subject: [String] = []
    @Option(help: "Another kind of shot.") var shot: String?
    @Option(help: "Python file that animates a custom shot.") var script: String?
    @Option(help: "studio or file.") var look: String?
    @Option(help: "dark, transparent or file.") var background: String?
    @Option(help: "Seconds of the whole shot.") var duration: Double?
    @Option(help: "draft, clay, medium or final.") var quality: String?
    @Option(help: "Samples per frame instead of those of the quality.") var samples: Int?

    func run() async throws {
        var request = BlenderShots.RenderRequest(id: id)
        request.samples = samples
        request.settings = settings; request.subject = subject.isEmpty ? nil : subject; request.shot = shot; request.script = script
        request.look = look; request.background = background; request.duration = duration; request.quality = quality
        let ready = request, version = edit.atVersion
        let result = try await BlenderCommand.watched(edit.global) { (shots, progress) async throws(PipelineError) in
            try await shots.render(ready, atVersion: version, progress: progress)
        }
        try Output.emit(result, lines: result.lines, json: edit.global.json)
    }
}

struct BlenderFrameCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "frame", abstract: "One full-size frame of a shot that is in the project, to judge light, materials and samples. Changes nothing.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Source or clip id (see eday timeline).") var id: String
    @Option(help: "Seconds from the start of the shot.") var at = 0.0
    @Option(name: .customLong("set"), help: "Try a setting, key=value. Repeatable.") var settings: [String] = []
    @Option(help: "final (default), medium, draft or clay.") var quality: String?
    @Option(help: "Samples per frame instead of those of the quality.") var samples: Int?

    func run() async throws {
        var request = BlenderShots.RenderRequest(id: id)
        request.settings = settings; request.quality = quality; request.samples = samples
        let ready = request, time = at
        let result = try await BlenderCommand.watched(global) { (shots, progress) async throws(PipelineError) in
            try await shots.frame(ready, at: time, progress: progress)
        }
        try Output.emit(result, lines: result.lines, json: global.json)
    }
}

struct BlenderRunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run", abstract: "Render every Blender clip on the timeline in medium or final quality, in place.",
        discussion: """
            medium: half size, every frame; picks the best setting that fits 4 minutes.
            final: full size, 16 samples; says the estimate and renders nothing when it is over 30 minutes.
            Unchanged clips that are already good enough are skipped. One that fails is reported and the rest go on. Cancelled runs continue where they stopped.
            """)
    @OptionGroup var global: GlobalOptions
    @Argument(help: "medium or final.") var quality: String
    @Option(help: "Minutes it may take.") var budget: Double?
    @Option(help: "Final only: samples per frame instead of 16.") var samples: Int?
    @Flag(help: "Only measure and say how long it would take.") var estimate = false

    func run() async throws {
        var request = BlenderShots.RunRequest(quality: quality)
        request.budget = budget.map { $0 * 60 }; request.samples = samples; request.estimateOnly = estimate
        let ready = request
        let result = try await BlenderCommand.watched(global) { (shots, progress) async throws(PipelineError) in
            try await shots.run(ready, progress: progress)
        }
        try Output.emit(result, lines: result.lines, json: global.json)
        if !result.failed.isEmpty { throw ExitCode(1) }
    }
}

struct BlenderGCCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "gc", abstract: "Delete rendered Blender clips that the project and its last 20 versions don't use.")
    @OptionGroup var global: GlobalOptions
    @Flag(help: "Only list them.") var dryRun = false

    func run() async throws {
        let dir = try ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())
        let result = try await guarded { () throws(PipelineError) in try BlenderGC.gc(projectDir: dir, dryRun: dryRun) }
        try Output.emit(result, lines: result.humanLines, json: global.json)
    }
}

struct BlenderMakeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "make", abstract: "Build a one-off model from a Python script into the project's blender/ folder.",
        discussion: """
            The script runs in an empty scene with bpy, scene, fps, total (frames), material("copper") and studio.
            Building again after changing the script is fine until someone changes the .blend itself; then use edit.
            """)
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Name of the model.") var name: String
    @Option(help: "Python script that builds the scene.") var script: String
    @Option(help: "Seconds the animation lasts.") var duration = 5.0

    func run() async throws {
        let result = try await BlenderCommand.watched(global) { (shots, progress) async throws(PipelineError) in
            try await shots.make(.init(name: name, script: script, duration: duration), progress: progress)
        }
        try Output.emit(result, lines: result.lines, json: global.json)
    }
}

struct BlenderEditCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "edit", abstract: "Run a Python script on a one-off as it is now, hand edits included, and save it.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Name of the one-off.") var file: String
    @Option(help: "Python script with the changes.") var script: String
    @Option(help: "Seconds the animation lasts.") var duration = 5.0

    func run() async throws {
        let result = try await BlenderCommand.watched(global) { (shots, progress) async throws(PipelineError) in
            try await shots.edit(file, script: script, duration: duration, progress: progress)
        }
        try Output.emit(result, lines: result.lines, json: global.json)
    }
}
