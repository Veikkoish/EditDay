import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation
import Synchronization

struct InboxCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "inbox", abstract: "Photos and videos sent from the phone, through your own server.",
        subcommands: [InboxListCommand.self, InboxFetchCommand.self, InboxDevicesCommand.self, InboxConnectCommand.self, InboxDisconnectCommand.self],
        defaultSubcommand: InboxListCommand.self)
}

struct InboxListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "What waits on the server, and the projects the phone can choose.")
    @Flag(help: "Print the summary as JSON.") var json = false

    func run() async throws {
        let inbox = Inbox(paths: EditDayPaths())
        let overview = try await guarded { () async throws(PipelineError) in
            let overview = try await inbox.overview()
            try await inbox.publishProjects()
            return overview
        }
        try Output.emit(overview, lines: overview.humanLines, json: json)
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

struct InboxDevicesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "devices", abstract: "The devices your server lets in; --remove shuts one out at once.")
    @Option(help: "Id of the device to shut out.") var remove: String?
    @Flag(help: "Print the summary as JSON.") var json = false

    func run() async throws {
        let inbox = Inbox(paths: EditDayPaths()), remove = remove
        let devices = try await guarded { () async throws(PipelineError) in
            if let remove { try await inbox.revoke(remove) }
            return try await inbox.devices()
        }
        try Output.emit(devices, lines: devices.map(\.line), json: json)
    }
}

struct InboxConnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "connect", abstract: "Connect this Mac to the server. Asks for the line that `pair mac` shows there.")
    @Argument(help: "Its address, https://…, when you have only the code.") var address: String?

    func run() async throws {
        // Asked for, not options: those stay in the shell's history.
        guard let place = address ?? ask("Line from the server (EditDay mac …): ") else { throw ValidationError("nothing was entered") }
        guard let host = Inbox.host(in: place) else { throw ValidationError("this is no address and no line from the server") }
        guard ask("Connect to \(host)? Media from it comes to this Mac, and it hears the names of your projects. [y/N] ")?.lowercased().hasPrefix("y") == true
        else { throw ExitCode(1) }
        guard let code = Inbox.hasCode(place) ? "" : ask("Code from the server: ") else { throw ValidationError("nothing was entered") }
        let inbox = Inbox(paths: EditDayPaths())
        try await guarded { () async throws(PipelineError) in try await inbox.connect(address: place, code: code) }
        print("connected to \(host)")
    }

    private func ask(_ question: String) -> String? {
        FileHandle.standardError.write(Data(question.utf8))
        return readLine().flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct InboxDisconnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "disconnect", abstract: "Sign this Mac out of the server.")

    func run() async throws {
        let told = try await guarded { () async throws(PipelineError) in try await Inbox(paths: EditDayPaths()).disconnect() }
        print(told ? "disconnected" : "disconnected here, but the server could not be told; revoke this Mac there too")
    }
}
