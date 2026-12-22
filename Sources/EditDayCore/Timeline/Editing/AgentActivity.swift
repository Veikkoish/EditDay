import Foundation

/// Disposable external-agent activity. Expiry prevents a crashed client leaving a permanent busy badge.
public struct AgentActivity: Codable, Equatable, Sendable {
    public var id: UUID
    public var tool: String
    public var expires: Date
    /// The process doing the work; when it is gone, so is the activity.
    public var pid: Int32?
    public init(tool: String, now: Date = .now) {
        id = UUID(); self.tool = tool; expires = now.addingTimeInterval(30 * 60)
        pid = ProcessInfo.processInfo.processIdentifier
    }
    private static let file = "derived/agent-activity.json"
    public static func load(directory: URL, now: Date = .now) -> Self? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)),
              let activity = try? JSONDecoder().decode(Self.self, from: data), activity.expires > now,
              activity.pid.map(ProcessLiveness.isRunning) ?? true else { return nil }
        return activity
    }
    public func save(directory: URL) throws {
        let url = directory.appendingPathComponent(Self.file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
    public func clear(directory: URL) {
        guard Self.load(directory: directory)?.id == id else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.file))
    }
}

extension AgentActivity {
    /// Shows `tool` as running in the app while `body` runs.
    public static func during<T, E: Error>(_ tool: String, directory: URL, _ body: () async throws(E) -> T) async throws(E) -> T {
        let activity = AgentActivity(tool: tool)
        try? activity.save(directory: directory)
        defer { activity.clear(directory: directory) }
        return try await body()
    }
}
