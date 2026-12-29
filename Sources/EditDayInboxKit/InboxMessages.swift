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
    /// The order on the phone; only its size counts.
    public var place: Int

    public init(name: String, kind: InboxKind, size: Int, sha256: String, project: String? = nil, wanted: String? = nil, place: Int = 0) {
        self.name = name; self.kind = kind; self.size = size; self.sha256 = sha256; self.project = project; self.wanted = wanted; self.place = place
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
    public var place: Int?

    /// The server takes no more either.
    static let mostBytes = 50 << 30

    /// Ids become folder names on the Mac, so they are looked at first.
    public var isSound: Bool {
        UUID(uuidString: id) != nil && id == id.lowercased() && (1...Self.mostBytes).contains(size) && sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil
            && (wanted.map { UUID(uuidString: $0) != nil } ?? true) && (project != nil || wanted != nil)
    }
}

/// What the server has for the Mac, in the order of the phone, and what the phone is still sending.
public struct InboxWaiting: Codable, Sendable, Equatable {
    public struct Coming: Codable, Sendable, Equatable {
        public var project: String?
        public var wanted: String?
        public var files: Int
        public var size: Int
    }
    public var items: [InboxItem]
    public var coming: [Coming]
}

public struct InboxDevice: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var role: String
    /// Seconds since 1970.
    public var added: Double
    public var seen: Double?
    /// The device that asks.
    public var you: Bool

    public init(id: String, name: String, role: String, added: Double, seen: Double? = nil, you: Bool = false) {
        self.id = id; self.name = name; self.role = role; self.added = added; self.seen = seen; self.you = you
    }
}

public struct InboxStatus: Codable, Sendable, Equatable {
    /// Bytes for new media.
    public var free: Int
    /// When the last backup was made, seconds since 1970.
    public var backup: Double?
    public init(free: Int, backup: Double? = nil) { self.free = free; self.backup = backup }
}
