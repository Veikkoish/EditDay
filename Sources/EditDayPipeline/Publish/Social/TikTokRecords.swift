import EditDayCore
import EditDayServices
import Foundation

/// One attempt to send the project's render to the TikTok inbox.
public struct TikTokAttempt: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case uploading, processing, done }

    public var state: State
    public var render: RenderFingerprint
    public var started: Date
    public var finished: Date?
    public var publishId: String
    /// The last status TikTok reported.
    public var status: String?
    public var openId: String
}

/// `<project>/publish.tiktok.json`. Separate from `publish.json`, so an older app can't drop it on save.
struct TikTokSidecar: Codable, Sendable, Equatable {
    static let fileName = "publish.tiktok.json"

    /// Never sent: TikTok inbox drafts have no caption field. Kept to paste in the TikTok app.
    var caption: String?
    var attempt: TikTokAttempt?
    /// The newest delivered draft; kept while an `--again` attempt is in flight.
    var sent: TikTokAttempt?

    static func load(projectDir: URL) throws(PublishError) -> TikTokSidecar {
        try SocialSupport.loadSidecar(Self.self, name: fileName, projectDir: projectDir, empty: TikTokSidecar())
    }

    func save(projectDir: URL) throws(PublishError) {
        try SocialSupport.saveSidecar(self, name: Self.fileName, projectDir: projectDir)
    }
}

/// The capability of an unfinished upload, under the home's `secrets/`.
struct TikTokSession: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    static let folder = "tiktok-sessions"

    var publishId: String
    var url: TikTokUploadURL
    var initAt: Date
    var plan: TikTokChunkPlan

    var description: String { "TikTokSession(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    static func store(paths: EditDayPaths, projectId: String) -> SecretFileStore<TikTokSession> {
        SecretFileStore(file: SocialSupport.sessionFile(paths: paths, folder: folder, projectId: projectId))
    }
}

public struct TikTokStatus: Codable, Sendable, Equatable {
    public var keysConfigured: Bool
    public var setupMessage: String?
    public var connected: Bool
    public var displayName: String?
    public var expired: Bool
    public var currentRender: String?
    public var renderMessage: String?
    public var caption: String?
    public var lastAttempt: TikTokAttempt.State?
    public var sentPublishId: String?

    public init(keysConfigured: Bool = true, connected: Bool = false, expired: Bool = false) {
        self.keysConfigured = keysConfigured; self.connected = connected; self.expired = expired
    }

    public var humanLines: [String] {
        var lines = ["keys: \(setupMessage ?? "configured")"]
        if !connected {
            lines.append("not connected (eday publish tiktok connect)")
        } else if expired {
            lines.append("sign-in expired; reconnect (eday publish tiktok connect)")
        } else {
            lines.append("connected as \(displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown account")")
        }
        if let currentRender { lines.append("render: \(currentRender)") }
        if let renderMessage { lines.append("render: \(renderMessage)") }
        if let sentPublishId { lines.append("sent to the TikTok inbox (\(sentPublishId))") }
        switch lastAttempt {
        case .uploading: lines.append("upload interrupted; run it again to resume")
        case .processing: lines.append("TikTok is processing the upload; run it again to check")
        case .done, nil: break
        }
        return lines
    }
}

public struct TikTokUploadResult: Codable, Sendable, Equatable {
    public var publishId: String
    public var status: String
    public var caption: String

    public static let instruction = "Open TikTok, find the draft in your inbox notifications, paste the caption, and post."

    public var humanLines: [String] {
        var lines = ["sent to the TikTok inbox (\(status))"]
        if !caption.isEmpty { lines.append("caption: \(caption)") }
        lines.append(Self.instruction)
        return lines
    }
}

/// What `upload --dry-run` prints.
public struct TikTokUploadPlan: Codable, Sendable, Equatable {
    public var file: String
    public var bytes: Int64
    public var duration: Double
    public var version: Int
    public var account: String
    public var chunks: TikTokChunkPlan
    public var note: String?

    public var humanLines: [String] {
        let last = chunks.range(chunks.count - 1)
        var lines = ["would send \(file) to the TikTok inbox of \(account)",
                     "v\(version), \(bytes / 1_000_000) MB, \(String(format: "%.1f", duration)) s",
                     "chunks: \(chunks.count) of \(chunks.chunkSize) bytes (last \(last.upperBound - last.lowerBound))"]
        if let note { lines.append("note: \(note)") }
        return lines
    }
}
