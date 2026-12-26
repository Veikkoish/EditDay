import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation
import Synchronization

struct PublishCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "publish", abstract: "Publish the final render.", subcommands: [PublishYouTubeCommand.self, PublishInstagramCommand.self, PublishTikTokCommand.self])
}

struct PublishYouTubeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "youtube", abstract: "Upload the current final render to YouTube.",
        discussion: "Exit codes: 1 setup, sign-in or validation; 2 upload in progress or already published; 4 YouTube or network failure (safe to retry).",
        subcommands: [YouTubeStatusCommand.self, YouTubeConnectCommand.self, YouTubeDisconnectCommand.self,
                      YouTubeUploadCommand.self])
}

struct YouTubeStatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Show setup, sign-in and upload state (offline).")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
        let paths = EditDayPaths()
        let status = try await guarded { () throws(PipelineError) in
            var dir: URL?
            do throws(PipelineError) {
                dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            } catch {
                guard error == .noActiveProject else { throw error }
            }
            return YouTubePublisher.live(paths: paths).status(projectDir: dir)
        }
        try Output.emit(status, lines: status.humanLines, json: global.json)
    }
}

struct YouTubeConnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "connect", abstract: "Sign in to YouTube in the browser.")

    func run() async throws {
        let paths = EditDayPaths()
        let title = try await guarded { () throws(PipelineError) in
            try await YouTubePublisher.live(paths: paths).connect { url in
                FileHandle.standardError.write(Data("Opening the browser to sign in. If it does not open, visit:\n\(url.absoluteString)\n".utf8))
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = [url.absoluteString]
                try? process.run()
            }
        }
        print("connected as \(title)")
    }
}

struct YouTubeDisconnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "disconnect", abstract: "Revoke the sign-in and delete the saved token.")

    func run() async throws {
        let paths = EditDayPaths()
        try await guarded { () throws(PipelineError) in try await YouTubePublisher.live(paths: paths).disconnect() }
        print("disconnected")
    }
}

struct YouTubeUploadCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "upload", abstract: "Upload the final render of the current version. Resumable.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Video title, 1-100 characters (default: the saved draft).") var title: String?
    @Option(help: "Video description (default: the saved draft).") var description: String?
    @Option(name: .customLong("description-file"), help: "Read the description from a file.") var descriptionFile: String?
    @Option(help: "private, unlisted or public.", transform: {
        guard let value = YouTubePrivacy(rawValue: $0) else { throw ValidationError("choose private, unlisted or public") }
        return value
    }) var privacy: YouTubePrivacy = .private
    @Flag(help: "Upload another copy even if this project was already published.") var again = false
    @Flag(name: .customLong("dry-run"), help: "Resolve and validate, print the plan, send nothing.") var dryRun = false

    func validate() throws {
        if description != nil && descriptionFile != nil {
            throw ValidationError("use --description or --description-file, not both")
        }
    }

    func run() async throws {
        let paths = EditDayPaths()
        let publisher = YouTubePublisher.live(paths: paths)
        let (dir, drafts) = try await guarded { () throws(PipelineError) in
            let dir = try ProjectResolver.resolve(explicit: global.project, paths: paths)
            var text = description
            if let descriptionFile {
                do { text = try String(contentsOf: fileURL(descriptionFile), encoding: .utf8) } catch {
                    throw PipelineError.publish(.invalid("cannot read \(descriptionFile)"))
                }
            }
            return (dir, try publisher.resolveDrafts(projectDir: dir, title: title, description: text, privacy: privacy))
        }
        if dryRun {
            let plan = try await guarded { () throws(PipelineError) in try publisher.plan(projectDir: dir, drafts: drafts) }
            try Output.emit(plan, lines: plan.humanLines, json: global.json)
            return
        }
        let again = again
        let result = try await guarded { () throws(PipelineError) in
            let last = Mutex(-1)
            return try await publisher.upload(projectDir: dir, drafts: drafts, again: again) { fraction in
                let percent = Int(fraction * 100)
                let changed = last.withLock { value in
                    defer { value = percent }
                    return value != percent
                }
                if changed { FileHandle.standardError.write(Data("uploading \(percent)%\n".utf8)) }
            }
        }
        try Output.emit(result, lines: result.humanLines, json: global.json)
    }
}
