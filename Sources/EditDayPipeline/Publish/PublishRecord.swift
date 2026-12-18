import EditDayServices
import Foundation

public enum YouTubePrivacy: String, Codable, Sendable, CaseIterable, Identifiable {
    case `private`, unlisted, `public`
    public var id: String { rawValue }
}

/// Title, description and privacy as last entered.
public struct PublishDrafts: Codable, Sendable, Equatable {
    public var title: String
    public var description: String
    public var privacy: YouTubePrivacy

    public init(title: String = "", description: String = "", privacy: YouTubePrivacy = .private) {
        self.title = title; self.description = description; self.privacy = privacy
    }
}

/// Identity of a render file: a changed file never resumes an old upload session.
public struct RenderFingerprint: Codable, Sendable, Equatable {
    public var path: String
    public var size: Int64
    public var mtime: Double
    public var sha256: String
}

public struct YouTubeUploadRecord: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case uploading, done }

    public var state: State
    public var render: RenderFingerprint
    public var started: Date
    public var finished: Date?
    public var videoId: String?
    /// The privacy YouTube returned.
    public var privacy: String?
    public var channel: String?
}

/// `<project>/publish.json`. It lives outside `project.json`, so undo and versions never touch it.
public struct PublishRecord: Codable, Sendable, Equatable {
    public struct YouTube: Codable, Sendable, Equatable {
        /// The newest upload attempt.
        public var upload: YouTubeUploadRecord?
        /// The newest finished upload; kept while an `--again` attempt is in flight.
        public var published: YouTubeUploadRecord?

        public init() {}
    }

    public var drafts: PublishDrafts?
    public var youtube: YouTube

    public init(drafts: PublishDrafts? = nil, youtube: YouTube = YouTube()) {
        self.drafts = drafts; self.youtube = youtube
    }

    public static let fileName = "publish.json"

    static func load(projectDir: URL) throws(PublishError) -> PublishRecord {
        let url = projectDir.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return PublishRecord() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let record = try? decoder.decode(PublishRecord.self, from: data) else {
            // Never treat an unreadable record as "not published": that could upload a duplicate.
            throw .invalid("cannot read \(url.path); fix or remove it (it records what was already uploaded)")
        }
        return record
    }

    /// Caller must hold `PublishLock`.
    func save(projectDir: URL) throws(PublishError) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            guard let data = try? encoder.encode(self) else { throw YouTubeError.io("cannot encode publish.json") }
            try PrivateFile.write(data, to: projectDir.appendingPathComponent(Self.fileName))
        } catch {
            throw .invalid("cannot write \(projectDir.appendingPathComponent(Self.fileName).path)")
        }
    }
}
