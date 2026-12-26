import EditDayCore
import Foundation

/// How Claude Code is started for one message.
public struct AgentLaunch: Sendable, Equatable {
    /// The project; Claude Code reads inside it without asking.
    public var folder: URL
    public var arguments: [String]
    public var environment: [String: String]

    public init(folder: URL, arguments: [String], environment: [String: String]) {
        self.folder = folder; self.arguments = arguments; self.environment = environment
    }
}

public enum AgentOutput: Sendable, Equatable {
    case line(Data)
    /// It is gone, with the end of what it wrote to stderr.
    case ended(status: Int32, errors: String)
}

/// A running Claude Code.
public protocol AgentConnection: Sendable {
    var output: AsyncStream<AgentOutput> { get }
    func send(_ message: AgentMessage)
    /// Nothing more to say: it ends when it is done.
    func finish()
    /// Ends it and everything it started, politely first.
    func stop()
}

/// Something that can be started as Claude Code: the real program, or a stand-in for tests.
public protocol AgentProgram: Sendable {
    func start(_ launch: AgentLaunch) throws(AgentProgramError) -> any AgentConnection
}

public enum AgentProgramError: Error, Sendable, Equatable {
    case notInstalled
    case cannotStart(String)

    public var message: String {
        switch self {
        case .notInstalled: "Claude Code is not installed on this Mac. Install it, log in once in Terminal with `claude`, then try again."
        case .cannotStart(let why): "Claude Code could not be started: \(why)"
        }
    }
}
