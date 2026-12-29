import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct CaptionsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "captions", abstract: "Caption cards, their look, and keywords.",
        discussion: """
            eday captions [--lowercase]                          group the transcript into caption cards
            eday captions style                                  the look now, and the presets
            eday captions style preset=word-box                  one look for every caption
            eday captions style highlight=color "highlightColor=#FFE600" pop=card
            eday captions keyword 12 15-16                       words by index from eday transcript
            eday captions keyword --at 4.2 --word battery        in the caption at that time (without --word all of it)
            eday captions keyword 12 --off                       (or --all --off) not a keyword any more
            eday captions keyword                                the keywords there are
            eday captions translate fi                           the captions, numbered, to translate
            eday captions show fi                                (or original) the language that is drawn
            """,
        subcommands: [Group.self, Style.self, Keyword.self, Translate.self, Show.self], defaultSubcommand: Group.self)

    struct Group: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Group the transcript into caption cards (the default).")
        @OptionGroup var global: GlobalOptions
        @Flag(help: "Lowercase card text (CapCut style).") var lowercase = false

        func run() async throws {
            let paths = EditDayPaths()
            let summary = try await guarded { () throws(PipelineError) in
                let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
                return try GenerateCaptions().run(lowercase: lowercase, projectDir: dir)
            }
            try Output.emit(summary, lines: summary.humanLines, json: global.json)
        }
    }

    struct Style: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show or change how every caption looks.",
            discussion: """
                highlight: none, color or box, on the word being said. pop: none, card (the caption) or word (each word when it is said).
                A preset replaces the whole look; settings after it are on top. Quote colors: "color=#FFFFFF".
                """)
        @OptionGroup var options: EditOptions
        @Argument(help: "key=value: \(CaptionStyleEdit.keys.joined(separator: ", ")).") var settings: [String] = []

        func run() async throws {
            guard settings.isEmpty else {
                return try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.setCaptionStyle(settings) }
            }
            let report = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: try ProjectResolver.resolve(explicit: options.global.project, paths: EditDayPaths())).captionStyle()
            }
            try Output.emit(report, lines: report.humanLines, json: options.global.json)
        }
    }

    struct Keyword: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Mark words that take the keyword color, or list them.")
        @OptionGroup var options: EditOptions
        @Argument(help: "Word indices or ranges from eday transcript, e.g. 12 15-16.") var words: [String] = []
        @Option(help: "Timeline seconds: the caption that shows then.") var at: Double?
        @Option(help: "With --at: only this word of it.") var word: String?
        @Flag(help: "Not a keyword any more.") var off = false
        @Flag(help: "With --off: every keyword.") var all = false

        func validate() throws {
            if all { guard off, words.isEmpty, at == nil, word == nil else { throw ValidationError("--all goes with --off alone") } }
            if word != nil, at == nil { throw ValidationError("--word needs --at") }
            if at != nil, !words.isEmpty { throw ValidationError("give word indices or --at, not both") }
            if off, !all, words.isEmpty, at == nil { throw ValidationError("say which: word indices, --at or --all") }
            _ = try indices()
        }

        private func indices() throws -> [Int] {
            try words.flatMap { part -> [Int] in
                let ends = part.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
                guard let first = ends.first ?? nil, let last = ends.last ?? nil, ends.count <= 2, first >= 0, last >= first, last - first < 10_000 else {
                    throw ValidationError("\"\(part)\" is no word index or range (see eday transcript)")
                }
                return Array(first...last)
            }
        }

        func run() async throws {
            let ids = try indices()
            if all {
                try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.clearKeywords() }
            } else if let at {
                try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.setKeywords(!off, at: at, word: word) }
            } else if !ids.isEmpty {
                try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.setKeywords(!off, words: ids) }
            } else {
                let report = try await guarded { () throws(PipelineError) in
                    try await AgentEdits(projectDir: try ProjectResolver.resolve(explicit: options.global.project, paths: EditDayPaths())).captionKeywords()
                }
                try Output.emit(report, lines: report.humanLines, json: options.global.json)
            }
        }
    }
}
