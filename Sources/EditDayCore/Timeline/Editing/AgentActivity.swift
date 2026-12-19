import Foundation

/// Disposable external-agent activity. Expiry prevents a crashed client leaving a permanent busy badge.
public struct AgentActivity: Codable, Equatable, Sendable {
    public var id: UUID
    public var tool: String
    public var expires: Date
    public init(tool: String, now: Date = .now) {
        id = UUID(); self.tool = tool; expires = now.addingTimeInterval(30 * 60)
    }
    private static let file = "derived/agent-activity.json"
    public static func load(directory: URL, now: Date = .now) -> Self? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)),
              let activity = try? JSONDecoder().decode(Self.self, from: data), activity.expires > now else { return nil }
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
