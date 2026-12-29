import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

extension CaptionsCommand {
    struct Translate: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the captions to translate, or save their translations.",
            discussion: """
                eday captions translate fi                       number=original, sentence by sentence
                eday captions translate fi '0=Tänään rakennan' '1=' '2=pienen lentokoneen'
                eday captions translate fi --file fi.txt         the same, one a line
                eday captions translate fi --remove
                Nothing after the = keeps the text before it on screen, for a phrase that needs fewer captions. The originals stay as they are.
                """)
        @OptionGroup var options: EditOptions
        @Argument(help: "Language of the translation, e.g. fi or Finnish.") var language: String
        @Argument(help: "number=text, in single quotes.") var texts: [String] = []
        @Option(help: "A text file with one number=text a line.") var file: String?
        @Flag(help: "Delete this translation.") var remove = false

        func validate() throws {
            if remove, !texts.isEmpty || file != nil { throw ValidationError("--remove goes alone") }
        }

        func run() async throws {
            let name = language
            let language = try await guarded { () throws(PipelineError) in try AgentEdits.language(name) }
            if remove {
                return try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.removeTranslation(language) }
            }
            var lines = texts
            if let file {
                guard let read = try? String(contentsOf: fileURL(file), encoding: .utf8) else { throw ValidationError("cannot read \(file) as UTF-8 text") }
                lines += read.split(whereSeparator: \.isNewline).map(String.init)
            }
            let given = lines
            let wanted = try await guarded { () throws(PipelineError) in try AgentEdits.translations(given) }
            guard wanted.isEmpty else {
                return try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.translateCaptions(wanted, to: language) }
            }
            guard file == nil else { throw ValidationError("the file has no number=text lines") }
            let report = try await guarded { () throws(PipelineError) in
                try await AgentEdits(projectDir: try ProjectResolver.resolve(explicit: options.global.project, paths: EditDayPaths())).captionTranslation(language)
            }
            try Output.emit(report, lines: report.humanLines, json: options.global.json)
        }
    }

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Choose the language of the captions on screen and in subtitles: a translation, or original.")
        @OptionGroup var options: EditOptions
        @Argument(help: "A language with a translation, or original.") var language: String

        func run() async throws {
            let wanted: SpeechLanguage? = language == "original" ? nil : try await guarded { () throws(PipelineError) in try AgentEdits.language(language) }
            try await AgentCommand.run(options) { edits throws(PipelineError) in try await edits.showCaptions(in: wanted) }
        }
    }
}
