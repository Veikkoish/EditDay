import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct LookCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "look", abstract: "A clip's own picture with a grid of picture fractions, to find where something is.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Clip id: an overlay, or V1:c3.") var id: String
    @Option(help: "Timeline seconds (default: the middle of the clip).") var at: Double?
    @Option(parsing: .unconditional, help: "Look closer at a part: x,y,width,height in picture fractions.") var region: String?

    func run() async throws {
        let region = try region.map { try MaskInput.box($0) }
        let (url, lines) = try await guarded { () throws(PipelineError) in
            try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).look(id, at: at, region: region)
        }
        try Output.emit(["file": url.path], lines: lines, json: global.json)
    }
}

enum MaskInput {
    static func numbers(_ text: String) throws -> [Double] {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == " " }), numbers = parts.compactMap { Double($0) }
        guard numbers.count == parts.count else { throw ValidationError("'\(text)' must be numbers with commas") }
        return numbers
    }

    static func box(_ text: String) throws -> NormalizedRect {
        let n = try numbers(text)
        guard n.count == 4 else { throw ValidationError("a box is x,y,width,height") }
        return NormalizedRect(x: n[0], y: n[1], width: n[2], height: n[3])
    }

    static func points(_ text: String) throws -> [PicturePoint] {
        let n = try numbers(text)
        guard n.count >= 6, n.count.isMultiple(of: 2) else { throw ValidationError("give three or more corners: x,y x,y x,y") }
        return stride(from: 0, to: n.count, by: 2).map { PicturePoint(x: n[$0], y: n[$0 + 1]) }
    }
}

/// Where the thing is in one picture.
struct MaskPlace: ParsableArguments {
    @Option(help: "Timeline seconds of the picture you looked at.") var at: Double
    @Option(parsing: .unconditional, help: "Box around the thing: x,y,width,height in picture fractions, as eday look labels them.") var box: String?
    @Option(parsing: .unconditional, help: "Or its corners in order: \"x,y x,y x,y x,y\". Corners outside the picture are fine.") var points: String?

    func validate() throws {
        guard (box != nil) != (points != nil) else { throw ValidationError("give --box or --points") }
    }

    func spot() throws -> MaskSpot {
        if let points { return MaskSpot(time: at, points: try MaskInput.points(points)) }
        return MaskSpot(time: at, box: try MaskInput.box(box ?? ""))
    }
}

struct MaskCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mask", abstract: "Highlight or ring a thing in a clip; the mark stays on it while it or the camera moves.",
        discussion: """
            1. eday look <clip> --at S      find the thing in the picture
            2. eday mask add <clip> --name trackpad --at S --box x,y,w,h      (--style ring = only an outline)
            3. eday mask check <clip>       look at the result; eday mask fix where it is off
            Change it with eday set: h1.grow=1.2, h1.color=#FFFFFF, h1.shape=box, h1.start=12.
            """,
        subcommands: [Add.self, Fix.self, Track.self, Check.self, Remove.self])

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Mark a thing and follow it through the clip.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Clip id: an overlay, or V1:c3.") var id: String
        @Option(help: "What it is, e.g. trackpad.") var name: String?
        @OptionGroup var place: MaskPlace
        @Option(help: "highlight (dims everything else softly), ring (only an outline) or underline.") var style = "highlight"
        @Flag(help: "Oval instead of a box with soft corners.") var round = false
        @Option(help: "#RRGGBB, for a ring or underline.") var color: String?
        @Option(help: "Show it from here, timeline seconds (default: the whole clip).") var from: Double?
        @Option(help: "Until here.") var until: Double?
        @Flag(help: "Leave it at its place in the picture.") var still = false

        func run() async throws {
            guard let style = MaskLook.Style(rawValue: style) else { throw ValidationError("--style is highlight, ring or underline") }
            let spot = try place.spot(), look = MaskLook(style: style, round: round, color: color)
            try await AgentCommand.run(options) { edits throws(PipelineError) in
                try await edits.addMask(id, name: name, spot: spot, look: look, from: from, until: until, following: !still)
            }
        }
    }

    struct Fix: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Say where the thing really is at a moment, and follow it again.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Clip id.") var id: String
        @Argument(help: "Mark id, e.g. h1.") var mark: String
        @OptionGroup var place: MaskPlace

        func run() async throws {
            let spot = try place.spot()
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.fixMask(id, mark: mark, spot: spot) }
        }
    }

    struct Track: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Follow again after the clip got longer, or make a mark that stands still follow.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Clip id.") var id: String
        @Argument(help: "Mark id, e.g. h1.") var mark: String
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.followMask(id, mark: mark) } }
    }

    struct Check: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Finished frames all through the mark on one sheet.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Clip id.") var id: String
        @Argument(help: "Mark id (default: all).") var mark: String?
        @Option(help: "How many frames, 2–12.") var frames = 8

        func run() async throws {
            let (url, lines) = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())).maskSheet(id, mark: mark, frames: frames)
            }
            try Output.emit(["file": url.path], lines: lines, json: global.json)
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take a mark off.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Clip id.") var id: String
        @Argument(help: "Mark id, e.g. h1.") var mark: String
        func run() async throws { try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.removeHighlight(id, mark: mark) } }
    }
}
