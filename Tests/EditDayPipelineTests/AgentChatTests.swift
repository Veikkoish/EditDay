import EditDayCore
import EditDayServices
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// A stand-in for Claude Code: answers what it is told by a closure. The real program is never started.
private final class FakeClaude: AgentProgram {
    typealias Script = @Sendable (FakeConnection, AgentMessage) -> Void
    let script: Script
    let launches = Mutex<[AgentLaunch]>([])
    init(_ script: @escaping Script) { self.script = script }
    func start(_ launch: AgentLaunch) throws(AgentProgramError) -> any AgentConnection {
        launches.withLock { $0.append(launch) }
        return FakeConnection(launch, script)
    }
}

private final class FakeConnection: AgentConnection {
    let output: AsyncStream<AgentOutput>
    let launch: AgentLaunch
    let heard = Mutex<[AgentMessage]>([])
    let stopped = Mutex(false)
    private let sink: AsyncStream<AgentOutput>.Continuation
    private let script: FakeClaude.Script

    init(_ launch: AgentLaunch, _ script: @escaping FakeClaude.Script) {
        (output, sink) = AsyncStream.makeStream(of: AgentOutput.self)
        self.launch = launch; self.script = script
    }
    func say(_ json: String) { sink.yield(.line(Data(json.utf8))) }
    func end(_ status: Int32 = 0, _ errors: String = "") { sink.yield(.ended(status: status, errors: errors)); sink.finish() }
    func done(_ text: String = "ok") { say(#"{"type":"result","subtype":"success","is_error":false,"result":"\#(text)"}"#) }
    func ask(_ id: String, _ command: String) {
        say(#"{"type":"control_request","request_id":"\#(id)","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"\#(command)"}}}"#)
    }
    func send(_ message: AgentMessage) { heard.withLock { $0.append(message) }; script(self, message) }
    func finish() { end() }
    func stop() { stopped.withLock { $0 = true }; end(143) }
}

@Suite struct AgentChatTests {
    private static let hello = #"{"type":"system","subtype":"init","session_id":"s1","model":"m"}"#

    private func make(_ f: SessionFixture, environment: [String: String] = ["PATH": "/usr/bin"], _ script: @escaping FakeClaude.Script) throws -> (AgentChat, FakeClaude) {
        let skills = f.dir.deletingLastPathComponent().appendingPathComponent("skills")
        try FileManager.default.createDirectory(at: skills.appendingPathComponent("editday"), withIntermediateDirectories: true)
        try Data("THE GUIDE".utf8).write(to: skills.appendingPathComponent("editday/SKILL.md"))
        let program = FakeClaude(script)
        return (AgentChat(projectDir: f.dir, paths: f.sb.paths, eday: URL(fileURLWithPath: "/App/MacOS/eday"), skills: skills, program: program,
                          environment: environment), program)
    }

    private func all(_ turn: AgentTurn, _ on: (AgentUpdate) -> Void = { _ in }) async -> [AgentUpdate] {
        var out: [AgentUpdate] = []
        for await update in turn.updates { out.append(update); on(update) }
        return out
    }

    @Test(.timeLimit(.minutes(1))) func aPlainCommandRunsAndAnotherOneWaitsForTheUser() async throws {
        let f = try SessionFixture()
        let answers = Mutex<[String: AgentMessage]>([:])
        let (chat, program) = try make(f) { claude, message in
            switch message {
            case .say(let text):
                #expect(text == "<editday-ui>\nselected: c1\n</editday-ui>\n\nmake it red")
                claude.say(Self.hello); claude.ask("a", "eday set c1 color=red")
            case .answer(let id, _, _):
                answers.withLock { $0[id] = message }
                if id == "a" { claude.ask("b", "rm -rf x") } else if id == "b" { claude.ask("c", "eday publish youtube upload") } else { claude.done() }
            default: break
            }
        }
        let turn = chat.send(AgentRequest(text: "make it red", context: ["selected: c1"], model: "opus"))
        let updates = await all(turn) { if case .question(let id, _, _, _) = $0 { turn.answer(id, allow: id == "c"); turn.answer(id, allow: true) } }
        #expect(updates.count == 4 && updates[0] == .event(.started(session: "s1", model: "m")) && updates.last == .ended(problem: nil), "\(updates)")
        #expect(answers.withLock { $0["a"] } == .answer(request: "a", input: ["command": "eday set c1 color=red"], refusal: nil))
        guard case .answer(_, _, let no?) = answers.withLock({ $0["b"] }), no.contains("said no") else { Issue.record("b"); return }
        guard case .answer(_, _, nil) = answers.withLock({ $0["c"] }) else { Issue.record("c"); return }
        let launch = try #require(program.launches.withLock { $0.first })
        #expect(launch.folder == f.dir && launch.arguments.contains("--setting-sources=") && launch.arguments.contains("opus") && !launch.arguments.contains("--resume"))
        #expect(!launch.arguments.contains("--allowedTools") && launch.arguments.contains(#"{"permissions":{"ask":["Bash","WebFetch","WebSearch"]}}"#))
        #expect(!launch.arguments.contains { $0.contains("skip-permissions") })
        let i = try #require(launch.arguments.firstIndex(of: "--append-system-prompt-file"))
        #expect(try String(contentsOfFile: launch.arguments[i + 1], encoding: .utf8).contains("THE GUIDE"))
    }

    @Test func itsEnvironmentHasThisProjectAndNoKeys() throws {
        let f = try SessionFixture()
        let (chat, _) = try make(f, environment: ["PATH": "/x:/usr/bin", "ANTHROPIC_API_KEY": "k", "ANTHROPIC_BASE_URL": "u",
                                                  "CLAUDE_CODE_USE_BEDROCK": "1",
                                                  "OPENAI_API_KEY": "k", "BRAVE_API_KEY": "k", "CLAUDECODE": "1", "LANG": "fi",
                                                  "EDITDAY_PROJECT": "/other"]) { _, _ in }
        let e = chat.childEnvironment(turn: "t")
        #expect(!e.keys.contains { $0.contains("KEY") || $0.contains("ANTHROPIC") || $0.contains("CLAUDE") } && e["LANG"] == "fi")
        #expect(e["EDITDAY_PROJECT"] == f.dir.path && e["EDITDAY_BY"] == "chat:t" && e["EDITDAY_HOME"] == f.sb.paths.home.path)
        #expect(e["PATH"]?.hasPrefix("/App/MacOS:/x:/usr/bin:") == true && e["PATH"]?.contains("/opt/homebrew/bin") == true)
    }

    @Test(.timeLimit(.minutes(1))) func onlyTheVersionsItMadeBelongToTheStep() async throws {
        let f = try SessionFixture()
        let (chat, _) = try make(f) { claude, message in
            guard case .say = message, let by = claude.launch.environment["EDITDAY_BY"] else { return }
            claude.say(Self.hello)
            let lines = [ProjectStore.Activity(time: "", command: "set", summary: "old", version: 900, by: "chat:other"),
                         ProjectStore.Activity(time: "", command: "set", summary: "theirs", version: 901),
                         ProjectStore.Activity(time: "", command: "set", summary: "mine", version: 902, by: by)]
            let store = ProjectStore(directory: claude.launch.folder)
            let data = lines.reduce((try? Data(contentsOf: store.activityFile)) ?? Data()) { $0 + ((try? JSONEncoder().encode($1)) ?? Data()) + Data([0x0A]) }
            try? data.write(to: store.activityFile)
            for id in ["t1", "t2"] { claude.say(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"x"}]}}"#) }
            claude.done()
        }
        let updates = await all(chat.send(AgentRequest(text: "x")))
        #expect(updates.filter { if case .edits = $0 { true } else { false } } == [.edits(step: "t1", [.init(version: 902, summary: "mine")])], "\(updates)")
    }

    @Test(.timeLimit(.minutes(1))) func aLostSessionStartsOverWithTheConversation() async throws {
        let f = try SessionFixture()
        let (chat, program) = try make(f) { claude, message in
            guard case .say(let text) = message else { return }
            if claude.launch.arguments.contains("--resume") { claude.end(1, "No conversation found with session ID: gone"); return }
            #expect(text.hasPrefix("<earlier-conversation>\nUser: hi"))
            claude.say(Self.hello); claude.done()
        }
        let updates = await all(chat.send(AgentRequest(text: "go on", session: "gone", recap: "User: hi")))
        #expect(updates == [.startedOver, .event(.started(session: "s1", model: "m")), .ended(problem: nil)])
        #expect(program.launches.withLock { $0.count } == 2)
    }

    @Test(.timeLimit(.minutes(1))) func stopAsksFirstThenEndsItAndLeavesNoQuestionOpen() async throws {
        let f = try SessionFixture()
        let (chat, _) = try make(f) { claude, message in
            if case .say = message { claude.say(Self.hello); claude.ask("a", "ls") }
        }
        let turn = chat.send(AgentRequest(text: "x"))
        let updates = await all(turn) { if case .question = $0 { turn.stop() } }
        #expect(updates.last == .ended(problem: nil))
        turn.answer("a", allow: true); turn.stop()
    }

    @Test(.timeLimit(.minutes(1))) func troubleIsToldInPlainWords() async throws {
        let f = try SessionFixture()
        func problem(_ script: @escaping FakeClaude.Script) async throws -> String? {
            let (chat, _) = try make(f, script)
            guard case .ended(let problem) = await all(chat.send(AgentRequest(text: "x"))).last else { return "no end" }
            return problem
        }
        let login = try await problem { claude, message in
            if case .say = message { claude.say(#"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login"}"#) }
        }
        #expect(login?.contains("Open Terminal") == true)
        let expired = AgentTurn.plain("API Error: OAuth session expired and could not be refreshed")
        #expect(expired == "Your Claude Code login has expired. Open Terminal and run `claude auth login`, then send the message again.")
        let crash = try await problem { claude, message in if case .say = message { claude.say(Self.hello); claude.end(9) } }
        #expect(crash == "Claude Code stopped unexpectedly (9).")
        let option = try await problem { claude, message in if case .say = message { claude.end(1, "bad option") } }
        #expect(option == "bad option")
        // A request nobody knows is answered, or it would wait for ever.
        let unknown = try await problem { claude, message in
            if case .say = message { claude.say(#"{"type":"control_request","request_id":"q","request":{"subtype":"elicitation"}}"#) }
            if case .cannot(let id, _) = message { #expect(id == "q"); claude.done() }
        }
        #expect(unknown == nil)
        // It takes back a question.
        let (chat, _) = try make(f) { claude, message in
            if case .say = message { claude.ask("a", "ls"); claude.say(#"{"type":"control_cancel_request","request_id":"a"}"#); claude.done() }
        }
        let updates = await all(chat.send(AgentRequest(text: "x")))
        #expect(updates.dropFirst().first == .questionGone(request: "a"))
    }
}
