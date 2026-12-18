import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct PublishTikTokCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tiktok", abstract: "Send the current final render to your TikTok inbox as a draft.",
        discussion: "Exit codes: 1 setup, sign-in or validation; 2 upload in progress or already sent; 4 TikTok or network failure, or still processing (safe to run again).",
        subcommands: [TikTokStatusCommand.self, TikTokConnectCommand.self, TikTokDisconnectCommand.self,
                      TikTokUploadCommand.self])
}

struct TikTokStatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Show setup, sign-in and upload state (offline).")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let status = try await guarded { () throws(PipelineError) in
            TikTokPublisher.live(paths: paths).status(projectDir: try SocialCLI.optionalProject(global.project, paths: paths))
        }
        try Output.emit(status, lines: status.humanLines, json: global.json)
    }
}

struct TikTokConnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "connect", abstract: "Sign in to TikTok in the browser.")

    func run() async throws {
        let paths = EditDayPaths()
        let name = try await guarded { () throws(PipelineError) in
            try await TikTokPublisher.live(paths: paths).connect(openBrowser: SocialCLI.openBrowser)
        }
        print("connected as \(name)")
    }
}

struct TikTokDisconnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "disconnect", abstract: "Revoke the sign-in and delete the saved token.")

    func run() async throws {
        let paths = EditDayPaths()
        try await guarded { () throws(PipelineError) in try await TikTokPublisher.live(paths: paths).disconnect() }
        print("disconnected")
    }
}

struct TikTokUploadCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "upload", abstract: "Send the final render of the current version to the TikTok inbox. Resumable.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Caption to keep for pasting in TikTok; it is not sent (default: the saved draft).") var caption: String?
    @Option(name: .customLong("caption-file"), help: "Read the caption from a file.") var captionFile: String?
    @Flag(help: "Send another copy even if this project was already sent.") var again = false
    @Flag(name: .customLong("dry-run"), help: "Resolve and validate, print the plan, send nothing.") var dryRun = false

    func validate() throws {
        if caption != nil && captionFile != nil { throw ValidationError("use --caption or --caption-file, not both") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        let publisher = TikTokPublisher.live(paths: paths)
        let (dir, text) = try await guarded { () throws(PipelineError) in
            (try ProjectResolver.resolve(explicit: global.project, paths: paths), try SocialCLI.caption(caption, file: captionFile))
        }
        if dryRun {
            let plan = try await guarded { () throws(PipelineError) in try publisher.plan(projectDir: dir) }
            try Output.emit(plan, lines: plan.humanLines, json: global.json)
            return
        }
        let again = again
        let result = try await guarded { () throws(PipelineError) in
            try await publisher.upload(projectDir: dir, caption: text, again: again, progress: SocialCLI.progressPrinter())
        }
        try Output.emit(result, lines: result.humanLines, json: global.json)
    }
}
