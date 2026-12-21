import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation
import Synchronization

/// Helpers shared by `eday publish instagram` and `eday publish tiktok`.
enum SocialCLI {
    static func openBrowser(_ url: URL) {
        FileHandle.standardError.write(Data("Opening the browser to sign in. If it does not open, visit:\n\(url.absoluteString)\n".utf8))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [url.absoluteString]
        try? process.run()
    }

    /// The active or explicit project, or nil when there is none.
    static func optionalProject(_ explicit: String?, paths: EditDayPaths) throws(PipelineError) -> URL? {
        do throws(PipelineError) {
            return try ProjectResolver.resolve(explicit: explicit, paths: paths)
        } catch {
            guard error == .noActiveProject else { throw error }
            return nil
        }
    }

    static func caption(_ text: String?, file: String?) throws(PipelineError) -> String? {
        guard let file else { return text }
        do { return try String(contentsOf: fileURL(file), encoding: .utf8) } catch {
            throw .publish(.invalid("cannot read \(file)"))
        }
    }

    /// Prints progress to stderr, one line per changed percent.
    static func progressPrinter() -> @Sendable (SocialProgress) -> Void {
        let last = Mutex("")
        return { event in
            let line = switch event {
            case .uploading(let fraction): "uploading \(Int(fraction * 100))%"
            case .processing: "processing"
            case .notice(let text): text
            }
            let changed = last.withLock { value in
                defer { value = line }
                return value != line
            }
            if changed { FileHandle.standardError.write(Data("\(line)\n".utf8)) }
        }
    }
}

struct PublishInstagramCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "instagram", abstract: "Post the current final render as a public Instagram Reel.",
        discussion: "Exit codes: 1 setup, sign-in or validation; 2 upload in progress, already posted or unknown outcome; 4 Instagram or network failure, or still processing (safe to run again).",
        subcommands: [InstagramStatusCommand.self, InstagramConnectCommand.self, InstagramDisconnectCommand.self,
                      InstagramUploadCommand.self])
}

struct InstagramStatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Show setup, sign-in and post state (offline).")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let status = try await guarded { () throws(PipelineError) in
            InstagramPublisher.live(paths: paths).status(projectDir: try SocialCLI.optionalProject(global.project, paths: paths))
        }
        try Output.emit(status, lines: status.humanLines, json: global.json)
    }
}

struct InstagramConnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "connect", abstract: "Sign in to Instagram (through Facebook) in the browser.")
    @Option(help: "Select this Instagram account. With a valid sign-in, no browser is opened.") var account: String?

    func run() async throws {
        let paths = EditDayPaths()
        let account = account
        let username = try await guarded { () throws(PipelineError) in
            try await InstagramPublisher.live(paths: paths).connect(account: account, openBrowser: SocialCLI.openBrowser)
        }
        print("connected as @\(username)")
    }
}

struct InstagramDisconnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "disconnect", abstract: "Revoke the sign-in and delete the saved token.")

    func run() async throws {
        let paths = EditDayPaths()
        try await guarded { () throws(PipelineError) in try await InstagramPublisher.live(paths: paths).disconnect() }
        print("disconnected")
    }
}

struct InstagramUploadCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "upload", abstract: "Post the final render of the current version as a Reel. Public immediately.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Caption, up to 2200 characters (default: the saved draft).") var caption: String?
    @Option(name: .customLong("caption-file"), help: "Read the caption from a file.") var captionFile: String?
    @Flag(name: .customLong("no-feed"), help: "Show the Reel in the Reels tab only.") var noFeed = false
    @Option(name: .customLong("confirm-account"), help: "Required: the username that will post publicly.") var confirmAccount: String?
    @Flag(help: "Post another copy even if this project was already posted.") var again = false
    @Flag(name: .customLong("retry-publish"), help: "After an unknown outcome, and after checking that the Reel is not on Instagram: publish again.") var retryPublish = false
    @Flag(name: .customLong("dry-run"), help: "Resolve and validate, print the plan, send nothing.") var dryRun = false

    func validate() throws {
        if caption != nil && captionFile != nil { throw ValidationError("use --caption or --caption-file, not both") }
    }

    func run() async throws {
        let paths = EditDayPaths()
        let publisher = InstagramPublisher.live(paths: paths)
        let (dir, text) = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            let given = try SocialCLI.caption(caption, file: captionFile)
            return (dir, try publisher.resolveDraft(projectDir: dir, caption: given))
        }
        let feed = !noFeed, confirm = confirmAccount, again = again, retry = retryPublish
        if dryRun {
            let plan = try await guarded { () throws(PipelineError) in
                try publisher.plan(projectDir: dir, caption: text, shareToFeed: feed, confirmAccount: confirm)
            }
            try Output.emit(plan, lines: plan.humanLines, json: global.json)
            return
        }
        let result = try await guarded { () throws(PipelineError) in
            try await publisher.upload(projectDir: dir, caption: text, shareToFeed: feed, confirmAccount: confirm,
                                       again: again, retryPublish: retry, progress: SocialCLI.progressPrinter())
        }
        try Output.emit(result, lines: result.humanLines, json: global.json)
    }
}
