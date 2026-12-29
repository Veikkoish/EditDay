import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct CameraCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "camera", abstract: "Move a camera over a photo or video overlay.")
    @OptionGroup var options: EditOptions
    @Argument(help: "Overlay id.") var id: String
    @Option(help: "pushIn, pullOut, panLeft, panRight, panUp, panDown or tabletop, over the whole clip.") var preset: String?
    @Option(help: "JSON (or @file): [{time, hold, x, y, zoom, rotation}]. time = arrival in timeline seconds; x, y = picture point 0–1.") var stops: String?
    @Flag(help: "Remove the camera move.") var clear = false

    func validate() throws {
        guard [preset != nil, stops != nil, clear].filter({ $0 }).count == 1 else { throw ValidationError("give one of --preset, --stops or --clear") }
    }

    func run() async throws {
        let list = try stops.map(AgentCommand.json) ?? .array([])
        try await AgentCommand.run(options) { edits throws(PipelineError) in
            if let preset { return try await edits.camera(id, preset: preset) }
            return try await edits.camera(id, stops: list)
        }
    }
}

struct MarksCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "marks", abstract: "Draw marks at a place in a clip's picture. To mark a thing that moves, use eday mask. Change one with eday set.")
    @OptionGroup var options: EditOptions
    @Argument(help: "Clip id: an overlay, or V1:c3.") var id: String
    @Option(help: "JSON (or @file) to add: [{shape: ellipse|box|underline|spotlight, x, y, w, h (picture fractions, top-left), time, until, draw, color, width}].") var add: String?
    @Option(help: "The same JSON, replacing every mark.") var replace: String?
    @Option(help: "Remove this mark.") var remove: String?
    @Flag(help: "Remove every mark.") var clear = false

    func validate() throws {
        guard [add != nil, replace != nil, remove != nil, clear].filter({ $0 }).count == 1 else {
            throw ValidationError("give one of --add, --replace, --remove or --clear")
        }
    }

    func run() async throws {
        let list = try (add ?? replace).map(AgentCommand.json) ?? .array([])
        try await AgentCommand.run(options) { edits throws(PipelineError) in
            if let remove { return try await edits.removeHighlight(id, mark: remove) }
            return try await edits.highlights(id, marks: list, adding: add != nil)
        }
    }
}

struct KeyframesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "keyframes", abstract: "Animate an overlay's position, scale, opacity and rotation, or zoom a V1 clip.",
        discussion: "A V1 clip (V1:c3) takes time, scale (1–4, about the middle of the picture) and interpolation. For an even zoom: linear.")
    @OptionGroup var options: EditOptions
    @Argument(help: "Clip id: an overlay, or V1:c3.") var id: String
    @Option(help: "JSON (or @file): [{time (timeline seconds), x, y, scale, opacity, rotation, interpolation: smooth|linear|hold}].") var keys: String?
    @Flag(help: "Remove the animation.") var clear = false

    func validate() throws {
        guard (keys != nil) != clear else { throw ValidationError("give --keys or --clear") }
    }

    func run() async throws {
        let list = try keys.map(AgentCommand.json) ?? .array([])
        try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.keyframes(id, keys: list) }
    }
}
