import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct StyleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "style", abstract: "Creator styles: how you edit, saved from a finished video and applied to a new one.",
        discussion: """
            eday style save "My style"                    from this finished video
            eday style apply                              edit this video in your default style, or your only one
            eday style apply "My style" --without color   (or --only captions,audio)
            eday style apply --recut                      an edited video: cut it again too
            Parts: \(StylePart.allCases.map(\.rawValue).joined(separator: ", ")).
            Footage that is not edited yet is put on the timeline, transcribed on this Mac and rough cut first. An edited video
            keeps its cuts and shape. The edit is one undo step.
            """,
        subcommands: [List.self, Show.self, Save.self, Apply.self, Default.self, Delete.self], defaultSubcommand: List.self)

    static func parts(_ text: String) throws -> Swift.Set<StylePart> {
        Swift.Set(try text.split(separator: ",").map { word in
            let name = word.trimmingCharacters(in: .whitespaces).lowercased()
            guard let part = StylePart(rawValue: name) else {
                throw ValidationError("no part '\(name)'; parts: \(StylePart.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return part
        })
    }

    static func lines(_ style: CreatorStyle) -> [String] {
        ["style \"\(style.name)\""] + StylePart.allCases.map { "  \($0.rawValue): \(style.parts.summary($0) ?? "-")" }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "The saved styles.")
        @Flag(help: "Print as JSON.") var json = false

        func run() async throws {
            let library = StyleLibrary(), usual = library.defaultStyle?.id, (styles, problems) = library.list()
            let lines = styles.map { style in
                "\(style.name)\(style.id == usual ? " (default)" : ""): " + StylePart.allCases.filter(style.parts.known.contains).map(\.rawValue).joined(separator: ", ")
            }
            try Output.emit(styles, lines: (lines.isEmpty ? ["no styles yet; save one from a finished video with eday style save <name>"] : lines) + problems, json: json)
        }
    }

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "What a style contains. Without a name: your default style.")
        @Argument(help: "Its name.") var name: String?
        @Flag(help: "Print as JSON.") var json = false

        func run() async throws {
            let style = try await guarded { () throws(PipelineError) in try StyleLibrary().style(orDefault: name) }
            try Output.emit(style, lines: StyleCommand.lines(style), json: json)
        }
    }

    struct Save: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Save how this video is edited as a style.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Its name.") var name: String
        @Flag(help: "Replace a style of that name.") var replace = false

        func run() async throws {
            let style = try await guarded { () throws(PipelineError) in
                let library = StyleLibrary(), dir = try ProjectResolver.resolve(explicit: global.project, paths: EditDayPaths())
                let style = try library.read(from: dir, named: name)
                try library.save(style, replacing: replace, from: dir)
                return style
            }
            try Output.emit(style, lines: ["saved"] + StyleCommand.lines(style), json: global.json)
        }
    }

    struct Apply: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Edit this video in a style. Without a name: your default style.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Its name.") var name: String?
        @Option(help: "Only these parts, e.g. captions,color.") var only: String?
        @Option(help: "All but these parts.") var without: String?
        @Flag(help: "Cut an edited video again too.") var recut = false

        func validate() throws {
            guard only == nil || without == nil else { throw ValidationError("give --only or --without, not both") }
            _ = try only.map(StyleCommand.parts)
            _ = try without.map(StyleCommand.parts)
        }

        func run() async throws {
            let paths = EditDayPaths(), only = try only.map(StyleCommand.parts), without = try without.map(StyleCommand.parts) ?? []
            let report = try await guarded { () throws(PipelineError) in
                let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths), style = try StyleLibrary(paths: paths).style(orDefault: name)
                defer { LiveLine.say("") }
                return try await AgentActivity.during("edit", directory: dir) { () async throws(PipelineError) in
                    let parts = try ApplyStyle.parts(only: only, without: without, recut: recut, projectDir: dir)
                    return try await ApplyStyle(paths: paths).run(style, parts: parts, projectDir: dir) { step, done in
                        LiveLine.say(step + (done.map { " \(Int($0 * 100)) %" } ?? "…"))
                    }
                }
            }
            try Output.emit(report, lines: report.humanLines, json: global.json)
        }
    }

    struct Default: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Choose the style that \"my style\" means.")
        @Argument(help: "Its name.") var name: String

        func run() async throws {
            let style = try await guarded { () throws(PipelineError) in
                let library = StyleLibrary(), style = try library.style(named: name)
                try library.setDefault(style)
                return style
            }
            print("your default style is \"\(style.name)\"")
        }
    }

    struct Delete: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a style. Videos edited in it stay as they are.")
        @Argument(help: "Its name.") var name: String

        func run() async throws {
            let style = try await guarded { () throws(PipelineError) in try StyleLibrary().remove(named: name) }
            print("deleted style \"\(style.name)\"")
        }
    }
}
