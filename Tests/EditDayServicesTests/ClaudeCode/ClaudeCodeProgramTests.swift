import EditDayCore
import Foundation
import Testing
@testable import EditDayServices

/// Against little shell scripts; the real Claude Code is never started.
@Suite struct ClaudeCodeProgramTests {
    private func program(_ script: String, patience: Double = 3) throws -> (program: ClaudeCodeProgram, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("claude")
        try Data(("#!/bin/bash\n" + script).utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return (ClaudeCodeProgram(executable: url, patience: patience), folder)
    }

    private func start(_ script: String, patience: Double = 3) throws -> (any AgentConnection, URL) {
        let (program, folder) = try program(script, patience: patience)
        return (try program.start(AgentLaunch(folder: folder, arguments: ["-p"], environment: ["PATH": "/usr/bin:/bin", "MARK": "yes"])), folder)
    }

    private func all(_ connection: any AgentConnection) async -> (lines: [String], end: AgentOutput?) {
        var lines: [String] = [], end: AgentOutput?
        for await output in connection.output {
            if case .line(let line) = output { lines.append(String(decoding: line, as: UTF8.self)) } else { end = output }
        }
        return (lines, end)
    }

    @Test(.timeLimit(.minutes(1))) func linesGoBothWaysAndTheEndComesLast() async throws {
        let (connection, folder) = try start("pwd; echo \"$1 $MARK ${HOME:-none}\"; while read -r line; do echo \"got $line\"; done; echo oops >&2; printf last; exit 3")
        connection.send(.interrupt(request: "1"))
        connection.finish()
        let (lines, end) = await all(connection)
        #expect(lines.count == 4 && lines[0].hasSuffix(folder.lastPathComponent) && lines[1] == "-p yes none")
        #expect(lines[2].contains("interrupt") && lines[3] == "last" && end == .ended(status: 3, errors: "oops"))
    }

    @Test(.timeLimit(.minutes(1))) func muchOutputAndInputAtOnceDoesNotGetStuck() async throws {
        let (connection, _) = try start("for i in $(seq 1 40); do head -c 60000 /dev/zero | tr '\\0' x; echo; done; cat >/dev/null")
        for _ in 0..<20 { connection.send(.say(String(repeating: "y", count: 50_000))) }
        connection.finish()
        let (lines, end) = await all(connection)
        #expect(lines.count == 40 && lines.allSatisfy { $0.count == 60_000 } && end == .ended(status: 0, errors: ""))
    }

    @Test(.timeLimit(.minutes(1))) func sayingSomethingToAProgramThatIsGoneIsHarmless() async throws {
        let (connection, _) = try start("exit 0")
        _ = await all(connection)
        for _ in 0..<5 { connection.send(.say(String(repeating: "z", count: 200_000))) }
        connection.stop()
        connection.finish()
        try await Task.sleep(for: .milliseconds(200))
    }

    @Test(.timeLimit(.minutes(1))) func stopEndsWhatItStartedEvenWhenItWillNot() async throws {
        let (connection, folder) = try start("""
            /bin/sh -c 'trap "" TERM; echo $$ > child; while true; do sleep 0.2; done' &
            trap '' TERM
            while [ ! -s child ]; do sleep 0.05; done
            echo ready
            while true; do sleep 0.2; done
            """, patience: 0.5)
        var end: AgentOutput?
        for await output in connection.output { if case .line = output { connection.stop() } else { end = output } }
        guard case .ended(let status, _) = end else { Issue.record("no end"); return }
        #expect(status != 0)
        let text = try String(contentsOf: folder.appendingPathComponent("child"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let id = try #require(pid_t(text))
        for _ in 0..<100 where kill(id, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(kill(id, 0) != 0)
    }

    @Test func aProgramThatCannotBeStartedSaysSo() throws {
        let program = ClaudeCodeProgram(executable: URL(fileURLWithPath: "/nowhere/claude"))
        #expect(throws: AgentProgramError.self) {
            _ = try program.start(AgentLaunch(folder: URL(fileURLWithPath: "/tmp"), arguments: [], environment: [:]))
        }
    }
}
