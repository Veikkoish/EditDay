import Foundation

public enum InboxKind: String, Codable, Sendable { case photo, video, audio }

/// What the phone and the Mac say to the server. `server/tests/messages.json` holds an example of each, read by the tests of both sides.
public struct InboxPairing: Codable, Sendable, Equatable {
    public var device: String
    public var role: String
    public var token: String
}

public struct InboxProject: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

public struct InboxProjects: Codable, Sendable, Equatable {
    /// The Mac's projects, newest first.
    public var projects: [InboxProject]
    /// Asked for on the phone, not made on the Mac yet. The id is the phone's.
    public var wanted: [InboxProject]
    public init(projects: [InboxProject] = [], wanted: [InboxProject] = []) { self.projects = projects; self.wanted = wanted }
}

/// A file about to be sent, to a project or to one that is `wanted`.
public struct InboxAnnouncement: Codable, Sendable, Equatable {
    public var name: String
    public var kind: InboxKind
    public var size: Int
    public var sha256: String
    public var project: String?
    public var wanted: String?

    public init(name: String, kind: InboxKind, size: Int, sha256: String, project: String? = nil, wanted: String? = nil) {
        self.name = name; self.kind = kind; self.size = size; self.sha256 = sha256; self.project = project; self.wanted = wanted
    }
}

public struct InboxProgress: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case receiving, ready }
    public var id: String
    public var state: State
    public var partSize: Int
    public var missing: [Int]
}

/// Media that waits on the server for the Mac.
public struct InboxItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var kind: InboxKind
    public var size: Int
    public var sha256: String
    /// `project.id` on the Mac; nil while the project is only wanted.
    public var project: String?
    public var wanted: String?
    public var wantedTitle: String?

    /// The server takes no more either.
    static let mostBytes = 50 << 30

    /// Ids become folder names on the Mac, so they are looked at first.
    public var isSound: Bool {
        UUID(uuidString: id) != nil && id == id.lowercased() && (1...Self.mostBytes).contains(size) && sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil
            && (wanted.map { UUID(uuidString: $0) != nil } ?? true) && (project != nil || wanted != nil)
    }
}
