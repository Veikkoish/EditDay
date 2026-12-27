import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct TodoCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "todo", abstract: "The list of things EditDay itself should learn, for all projects.", subcommands: [Add.self, List.self])

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Note something EditDay cannot do yet, or does wrong.")
        @Argument(help: "What is missing, and what it is needed for, in a sentence.") var text: [String]

        func run() async throws {
            let list = TodoList(paths: EditDayPaths())
            let added = try await guarded { () throws(PipelineError) in
                do throws(StoreError) { return try list.add(text.joined(separator: " ")) } catch { throw .store(error) }
            }
            print(added ? "Added to \(list.file.path)" : "Already on the list")
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "What is still to do.")
        @Flag(help: "Print as JSON.") var json = false

        func run() async throws {
            let list = TodoList(paths: EditDayPaths())
            let open = try await guarded { () throws(PipelineError) in
                do throws(StoreError) { return try list.open() } catch { throw .store(error) }
            }
            try Output.emit(open, lines: open.isEmpty ? ["Nothing to do"] : open, json: json)
        }
    }
}
