import Darwin
import EditDayCore
import Foundation
import Synchronization

/// The user's own `claude`, with its own login (ADR 0036). Talks JSON lines over its input and output.
public struct ClaudeCodeProgram: AgentProgram {
    /// Given in tests and nowhere else.
    let executable: URL?
    var patience: Double

    public init() { executable = nil; patience = 3 }
    init(executable: URL, patience: Double = 3) { self.executable = executable; self.patience = patience }

    public static func locate(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        ProcessRunner.locate("claude", extraDirectories: [home.appendingPathComponent(".local/bin").path, home.appendingPathComponent(".claude/local").path,
                                                          "/opt/homebrew/bin", "/usr/local/bin"])
    }

    public func start(_ launch: AgentLaunch) throws(AgentProgramError) -> any AgentConnection {
        guard let program = executable ?? Self.locate() else { throw .notInstalled }
        return try ClaudeCodeProcess(program, launch, patience: patience)
    }
}

/// One started program. Its output arrives on the pipes' own threads, in order; what is sent leaves on a queue, so a full pipe
/// holds nobody up.
final class ClaudeCodeProcess: AgentConnection {
    let output: AsyncStream<AgentOutput>
    private let process: ProcessHandle
    private let input: FileHandle
    private let writing = DispatchQueue(label: "editday.agent.input")
    private let closed = Mutex(false)
    private let patience: Double

    private struct ProcessHandle: @unchecked Sendable { let process: Process }

    private struct Received: Sendable {
        var lines = LineSplitter()
        var errors = Data()
        /// Output, errors and the program itself.
        var open = 3
        var status: Int32 = 0
    }

    init(_ program: URL, _ launch: AgentLaunch, patience: Double) throws(AgentProgramError) {
        let process = Process(), input = Pipe(), out = Pipe(), errors = Pipe()
        process.executableURL = program
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.currentDirectoryURL = launch.folder
        process.standardInput = input; process.standardOutput = out; process.standardError = errors
        // Writing to a program that has gone must be an error, not the end of EditDay.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (stream, sink) = AsyncStream.makeStream(of: AgentOutput.self)
        let box = Shared(Received())
        @Sendable func close() {
            let last = box.value.withLock { state -> (Data?, Int32, String)? in
                state.open -= 1
                guard state.open == 0 else { return nil }
                return (state.lines.finish(), state.status, String(decoding: state.errors.suffix(4000), as: UTF8.self))
            }
            guard let last else { return }
            if let rest = last.0 { sink.yield(.line(rest)) }
            sink.yield(.ended(status: last.1, errors: last.2.trimmingCharacters(in: .whitespacesAndNewlines)))
            sink.finish()
        }
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return close() }
            for line in box.value.withLock({ $0.lines.add(data) }) { sink.yield(.line(line)) }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return close() }
            box.value.withLock { $0.errors = Data(($0.errors + data).suffix(8000)) }
        }
        process.terminationHandler = { process in
            box.value.withLock { $0.status = process.terminationStatus }
            RunningTools.remove(process)
            close()
            // A program it left running may keep the pipes open; the conversation does not wait for that.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                for handle in [out.fileHandleForReading, errors.fileHandleForReading] where handle.readabilityHandler != nil {
                    handle.readabilityHandler = nil
                    close()
                }
            }
        }
        do { try process.run() } catch {
            out.fileHandleForReading.readabilityHandler = nil; errors.fileHandleForReading.readabilityHandler = nil
            sink.finish()
            throw .cannotStart(error.localizedDescription)
        }
        RunningTools.add(process)
        self.output = stream; self.process = ProcessHandle(process: process); self.input = input.fileHandleForWriting; self.patience = patience
    }

    func send(_ message: AgentMessage) {
        let line = message.line
        writing.async { [self] in
            guard !closed.withLock({ $0 }) else { return }
            try? input.write(contentsOf: line)
        }
    }

    func finish() {
        writing.async { [self] in
            guard closed.withLock({ closed in defer { closed = true }; return !closed }) else { return }
            try? input.close()
        }
    }

    func stop() {
        let root = process.process.processIdentifier
        guard process.process.isRunning else { return }
        // Listed before anything ends: afterwards nobody knows whose they were.
        let family = [root] + ProcessFamily.descendants(of: root)
        for id in family { kill(id, SIGTERM) }
        finish()
        DispatchQueue.global().asyncAfter(deadline: .now() + patience) {
            for id in family where kill(id, 0) == 0 { kill(id, SIGKILL) }
        }
    }
}

/// A lock that closures can share.
private final class Shared<Value>: Sendable {
    let value: Mutex<Value>
    init(_ value: sending Value) { self.value = Mutex(value) }
}
