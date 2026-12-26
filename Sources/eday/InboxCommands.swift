import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation
import Synchronization

struct InboxCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "inbox", abstract: "Photos and videos sent from the phone, through your own server.",
        subcommands: [InboxListCommand.self, InboxFetchCommand.self, InboxConnectCommand.self, InboxDisconnectCommand.self],
        defaultSubcommand: InboxListCommand.self)
}

struct InboxListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "What waits on the server, and the projects the phone can choose.")
    @Flag(help: "Print the summary as JSON.") var json = false

    func run() async throws {
        let inbox = Inbox(paths: EditDayPaths())
        let entries = try await guarded { () async throws(PipelineError) in
            let entries = try await inbox.waiting()
            try await inbox.publishProjects()
            return entries
        }
        try Output.emit(entries, lines: entries.isEmpty ? ["nothing new"] : entries.map(\.description), json: json)
    }
}

struct InboxFetchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "fetch", abstract: "Download what waits into its projects.")
    @Argument(help: "Ids from eday inbox list (default: all).") var items: [String] = []
    @Option(help: "Put the named items in this project instead of the one chosen on the phone.") var project: String?
    @Flag(help: "Print the summary as JSON.") var json = false

    func validate() throws {
        if project != nil, items.isEmpty { throw ValidationError("--project needs the ids of the items to put there") }
    }

    func run() async throws {
        let last = Mutex("")
        let summary = try await guarded { () async throws(PipelineError) in
            try await Inbox(paths: EditDayPaths()).fetch(only: items.isEmpty ? nil : Set(items), into: project.map(fileURL)) { name, done in
                let line = "\(name) \(Int(done * 10) * 10)%"
                if last.withLock({ old in defer { old = line }; return old != line }) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }
            }
        }
        try Output.emit(summary, lines: summary.humanLines, json: json)
        if !summary.problems.isEmpty { throw ExitCode(1) }
    }
}

struct InboxConnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "connect", abstract: "Connect this Mac to the server. Asks for the code that `pair mac` shows there.")
    @Argument(help: "Its address in the private network, https://….") var address: String

    func run() async throws {
        // Asked for, not an option: options stay in the shell's history.
        FileHandle.standardError.write(Data("Code from the server: ".utf8))
        guard let code = readLine(), !code.isEmpty else { throw ValidationError("no code") }
        let inbox = Inbox(paths: EditDayPaths())
        try await guarded { () async throws(PipelineError) in try await inbox.connect(address: address, code: code) }
        print("connected to \(inbox.host ?? address)")
    }
}

struct InboxDisconnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "disconnect", abstract: "Forget the server on this Mac.")

    func run() async throws {
        try await guarded { () throws(PipelineError) in try Inbox(paths: EditDayPaths()).disconnect() }
        print("disconnected; to shut this Mac out for good, revoke it on the server too")
    }
}
