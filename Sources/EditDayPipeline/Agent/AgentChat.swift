import EditDayCore
import EditDayServices
import Foundation
import Synchronization

/// What the chat hears while a message is worked on.
public enum AgentUpdate: Sendable, Equatable {
    case event(AgentEvent)
    /// It waits until `AgentTurn.answer`.
    case question(request: String, tool: String, input: JSONValue, why: String)
    case questionGone(request: String)
    /// Versions a step made.
    case edits(step: String, [ChatLog.Entry.Edit])
    /// The earlier session could not be continued; a new one got the last of the conversation.
    case startedOver
    /// The last update.
    case ended(problem: String?)
}

/// One message to Claude Code about one project.
public struct AgentRequest: Sendable {
    public var text: String
    /// What "this" and "here" mean: `HereReport.humanLines` at the moment of sending.
    public var context: [String]
    public var model: String?
    public var session: String?
    /// The conversation so far in words, for when the session is gone.
    public var recap: String?

    public init(text: String, context: [String] = [], model: String? = nil, session: String? = nil, recap: String? = nil) {
        self.text = text; self.context = context; self.model = model; self.session = session; self.recap = recap
    }
}

/// The chat's way to Claude Code (ADR 0036): starts it for each message with the project pinned, answers what it may do by
/// itself, passes on the rest, and notes which versions it made.
public struct AgentChat: Sendable {
    public let projectDir: URL
    let paths: EditDayPaths
    /// The `eday` inside the app.
    let eday: URL
    /// Folder with the skills, `editday/SKILL.md` among them.
    let skills: URL
    let program: any AgentProgram
    let environment: [String: String]

    public init(projectDir: URL, paths: EditDayPaths, eday: URL, skills: URL, program: any AgentProgram = ClaudeCodeProgram(),
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.projectDir = projectDir; self.paths = paths; self.eday = eday; self.skills = skills; self.program = program
        self.environment = environment
    }

    static let tools = ["Bash", "Read", "Glob", "Grep", "Write", "Edit", "WebFetch", "WebSearch", "TodoWrite"]
    /// Rules Claude Code itself keeps, also for what it never asks about.
    static let forbidden = ["Read(//**/.env)", "Read(//**/.env.*)", "Read(//**/secrets/**)", "Read(//**/.ssh/**)",
                            "Edit(/project.json)", "Edit(/derived/**)", "Edit(/.history/**)"]

    /// Claude Code runs harmless-looking commands such as `cat` by itself; with this every command comes to `AgentPolicy` first.
    static let alwaysAsk = #"{"permissions":{"ask":["Bash","WebFetch","WebSearch"]}}"#

    public func send(_ request: AgentRequest) -> AgentTurn {
        AgentTurn(chat: self, request: request)
    }

    // MARK: - How it is started

    func launch(_ request: AgentRequest, turn: String) throws(PipelineError) -> AgentLaunch {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                         "--permission-prompt-tool", "stdio", "--permission-mode", "manual",
                         // No settings files: nothing in them can allow a command unseen.
                         "--setting-sources=", "--settings", Self.alwaysAsk, "--strict-mcp-config", "--tools", Self.tools.joined(separator: ","),
                         "--disallowedTools", Self.forbidden.joined(separator: ","),
                         "--append-system-prompt-file", try prompt().path]
        if let model = request.model { arguments += ["--model", model] }
        if let session = request.session { arguments += ["--resume", session] }
        return AgentLaunch(folder: projectDir, arguments: arguments, environment: childEnvironment(turn: turn))
    }

    /// The login of Claude Code itself is used, never a key that is billed (ADR 0008).
    func childEnvironment(turn: String) -> [String: String] {
        var out = environment.filter { name, _ in
            !(name.hasPrefix("ANTHROPIC_") || name.hasPrefix("CLAUDE_CODE_") || name.hasPrefix("CLAUDE_AGENT_") || name == "CLAUDECODE"
                || name.hasPrefix("AWS_") || name.hasPrefix("OPENAI_") || name.hasSuffix("_API_KEY") || name == "NODE_OPTIONS")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var folders = [eday.deletingLastPathComponent().path]
        for folder in (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] where !folders.contains(folder) {
            folders.append(folder)
        }
        out["PATH"] = folders.joined(separator: ":")
        out["HOME"] = out["HOME"] ?? home
        out["EDITDAY_HOME"] = paths.home.path
        out[ProjectResolver.pin] = projectDir.path
        out[ProjectStore.Activity.author] = Self.author(turn)
        // An export can take a while.
        out["BASH_DEFAULT_TIMEOUT_MS"] = "3600000"; out["BASH_MAX_TIMEOUT_MS"] = "3600000"
        return out
    }

    static func author(_ turn: String) -> String { "chat:\(turn)" }

    private func prompt() throws(PipelineError) -> URL {
        let guide = skills.appendingPathComponent("editday/SKILL.md")
        guard let skill = try? String(contentsOf: guide, encoding: .utf8) else { throw .user("EditDay's guide for Claude is missing. Install EditDay again.") }
        let text = """
            You work in the chat of EditDay, a video editor on this Mac, on the project that is open there. The user sees the video change as you edit.
            - Edit only with `eday` (it is on the PATH) and only this project; it is chosen already, so leave out `--project`, `eday open` and `eday new`.
            - Give each Bash call exactly one plain `eday` command, without pipes, variables, redirects or a second command, and a short description of what
              it does for the user. Those run right away; anything else makes the user answer a question first. Never run in the background.
            - "This" and "here" are explained in <editday-ui> at the start of a message: what was selected and where the playhead was when it was sent.
            - Answer in a sentence or two of plain words, in the user's language. No Markdown tables or headings. Say what changed, not how.
            - When something is missing from EditDay, note it with `eday todo add`; it needs no permission.
            - Paid services, publishing and deleting files need the user's yes every time.
            - More about colors: \(skills.appendingPathComponent("editday-color/SKILL.md").path)

            \(skill)
            """
        let url = paths.cacheDir.appendingPathComponent("agent/guide.md")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? String(contentsOf: url, encoding: .utf8)) != text { try Data(text.utf8).write(to: url, options: .atomic) }
        } catch { throw .user("Cannot write \(url.path): \(error.localizedDescription)") }
        return url
    }

    static func message(_ request: AgentRequest, recap: Bool) -> String {
        var parts: [String] = []
        if recap, let before = request.recap { parts.append("<earlier-conversation>\n\(before)\n</earlier-conversation>") }
        if !request.context.isEmpty { parts.append("<editday-ui>\n\(request.context.joined(separator: "\n"))\n</editday-ui>") }
        parts.append(request.text)
        return parts.joined(separator: "\n\n")
    }

    var policy: AgentPolicy {
        let config = try? Config.load(paths: paths)
        return AgentPolicy(project: projectDir, eday: eday.path, readable: [skills], speechEngine: config?.speechEngine ?? Config.defaultSpeechEngine)
    }

    /// Versions this turn made after `version`.
    func edits(turn: String, after version: Int) -> [ChatLog.Entry.Edit] {
        let all = (try? ProjectStore(directory: projectDir).activity()) ?? []
        return all.filter { $0.by == Self.author(turn) && $0.version > version }.map { .init(version: $0.version, summary: $0.summary) }
    }
}

/// A message being worked on.
public final class AgentTurn: Sendable {
    public let updates: AsyncStream<AgentUpdate>
    private let sink: AsyncStream<AgentUpdate>.Continuation
    private let id = UUID().uuidString.prefix(8).lowercased()

    private struct State {
        var connection: (any AgentConnection)?
        var stopped = false
        /// Questions waiting for an answer, with what was asked.
        var open: [String: JSONValue] = [:]
    }
    private let state = Mutex(State())

    init(chat: AgentChat, request: AgentRequest) {
        (updates, sink) = AsyncStream.makeStream(of: AgentUpdate.self)
        Task.detached(priority: .userInitiated) { [self] in
            let problem = await run(chat, request)
            state.withLock { $0.connection = nil; $0.open = [:] }
            sink.yield(.ended(problem: problem))
            sink.finish()
        }
    }

    /// Yes or no to a question. A second answer is ignored.
    public func answer(_ request: String, allow: Bool) {
        let found = state.withLock { state in state.open.removeValue(forKey: request).map { ($0, state.connection) } }
        guard let (input, connection) = found else { return }
        connection?.send(.answer(request: request, input: input, refusal: allow ? nil : "The user said no. Do not try it another way; say what you would have done."))
    }

    /// Stops what it is doing: asked first, ended when it does not listen.
    public func stop() {
        let connection = state.withLock { state in state.stopped = true; state.open = [:]; return state.connection }
        guard let connection else { return }
        connection.send(.interrupt(request: "stop"))
        Task.detached { try? await Task.sleep(for: .seconds(2)); connection.stop() }
    }

    private enum End { case done(String?), noSession }

    private func run(_ chat: AgentChat, _ request: AgentRequest) async -> String? {
        var request = request
        if case .done(let problem) = await talk(chat, request, recap: request.session == nil && request.recap != nil) { return problem }
        guard !state.withLock({ $0.stopped }) else { return nil }
        request.session = nil
        sink.yield(.startedOver)
        guard case .done(let problem) = await talk(chat, request, recap: true) else { return "Claude Code could not start a conversation." }
        return problem
    }

    private func talk(_ chat: AgentChat, _ request: AgentRequest, recap: Bool) async -> End {
        let connection: any AgentConnection
        do {
            connection = try chat.program.start(try chat.launch(request, turn: String(id)))
        } catch let error as AgentProgramError { return .done(error.message) } catch let error as PipelineError { return .done(error.message) } catch {
            return .done(error.localizedDescription)
        }
        let early = state.withLock { state in state.connection = connection; return state.stopped }
        if early { connection.stop() }
        connection.send(.hello(request: "hello"))
        connection.send(.say(AgentChat.message(request, recap: recap)))

        let policy = chat.policy
        var version = (try? ProjectStore(directory: chat.projectDir).load().version) ?? 0
        var finished = false, problem: String?, started = false
        for await output in connection.output {
            guard case .line(let line) = output else {
                guard case .ended(let status, let errors) = output else { continue }
                if state.withLock({ $0.stopped }) { return .done(nil) }
                if request.session != nil, !started, Self.lostSession(errors) || Self.lostSession(problem) { return .noSession }
                return .done(finished ? problem.map(Self.plain) : Self.plain(errors.isEmpty ? "Claude Code stopped unexpectedly (\(status))." : errors))
            }
            for event in AgentEvent.parse(line) {
                switch event {
                case .asks(let id, let tool, let input, _):
                    switch policy.decide(tool: tool, input: input) {
                    case .allow: connection.send(.answer(request: id, input: input, refusal: nil))
                    case .deny(let why): connection.send(.answer(request: id, input: input, refusal: why))
                    case .ask(let why):
                        let waits = state.withLock { state in
                            guard !state.stopped else { return false }
                            state.open[id] = input
                            return true
                        }
                        if waits { sink.yield(.question(request: id, tool: tool, input: input, why: why)) }
                    }
                case .withdrew(let id):
                    if state.withLock({ $0.open.removeValue(forKey: id) }) != nil { sink.yield(.questionGone(request: id)) }
                case .wants(let id, let what): connection.send(.cannot(request: id, what: what))
                case .finished(let end):
                    finished = true; problem = end
                    connection.finish()
                    // It should end by itself now.
                    Task.detached { try? await Task.sleep(for: .seconds(10)); connection.stop() }
                case .used(let id, _, _):
                    sink.yield(.event(event))
                    let edits = chat.edits(turn: String(self.id), after: version)
                    if let last = edits.last { version = last.version; sink.yield(.edits(step: id, edits)) }
                case .started(_, _): started = true; sink.yield(.event(event))
                default: sink.yield(.event(event))
                }
            }
        }
        return .done(finished ? problem.map(Self.plain) : "Claude Code stopped unexpectedly.")
    }

    private static func lostSession(_ text: String?) -> Bool { text?.contains("No conversation found") == true }

    /// The commonest trouble in words that help.
    static func plain(_ problem: String) -> String {
        let words = problem.lowercased()
        if ["not logged in", "/login", "failed to authenticate", "oauth session", "oauth token"].contains(where: words.contains) {
            let expired = words.contains("expired") ? "Your Claude Code login has expired." : "Claude Code is not logged in."
            return "\(expired) Open Terminal and run `claude auth login`, then send the message again."
        }
        return String(problem.prefix(600))
    }
}
