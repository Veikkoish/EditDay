import EditDayCore
import EditDayServices
import Foundation

/// One attempt to post the project as a Reel.
public struct InstagramAttempt: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case uploading, processing, publishAttempted, unknownOutcome, done
    }

    public var state: State
    public var render: RenderFingerprint
    public var started: Date
    public var finished: Date?
    /// Not a capability: it is useless without a token.
    public var containerId: String
    public var mediaId: String?
    public var permalink: String?
    public var account: String
    public var igUserId: String
    public var caption: String
    public var shareToFeed: Bool

    /// True from the moment `media_publish` may have been sent until its outcome is known.
    var mayHavePosted: Bool { state == .publishAttempted || state == .unknownOutcome }
}

/// `<project>/publish.instagram.json`. Separate from `publish.json`, so an older app can't drop it on save.
struct InstagramSidecar: Codable, Sendable, Equatable {
    static let fileName = "publish.instagram.json"

    var caption: String?
    var shareToFeed: Bool?
    /// The newest attempt.
    var attempt: InstagramAttempt?
    /// The newest finished post; kept while an `--again` attempt is in flight.
    var published: InstagramAttempt?

    static func load(projectDir: URL) throws(PublishError) -> InstagramSidecar {
        try SocialSupport.loadSidecar(Self.self, name: fileName, projectDir: projectDir, empty: InstagramSidecar())
    }

    func save(projectDir: URL) throws(PublishError) {
        try SocialSupport.saveSidecar(self, name: Self.fileName, projectDir: projectDir)
    }
}

/// The capability of an unfinished upload, under the home's `secrets/`.
struct InstagramSession: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    static let folder = "instagram-sessions"

    var containerId: String
    var uri: InstagramUploadURI

    var description: String { "InstagramSession(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    static func store(paths: EditDayPaths, projectId: String) -> SecretFileStore<InstagramSession> {
        SecretFileStore(file: SocialSupport.sessionFile(paths: paths, folder: folder, projectId: projectId))
    }
}

public struct InstagramStatus: Codable, Sendable, Equatable {
    public var keysConfigured: Bool
    public var setupMessage: String?
    public var connected: Bool
    /// The selected account; nil until one is picked.
    public var account: String?
    public var accounts: [String]
    public var daysLeft: Int?
    public var expired: Bool
    public var currentRender: String?
    public var renderMessage: String?
    public var caption: String?
    public var shareToFeed: Bool?
    public var lastAttempt: InstagramAttempt.State?
    public var attemptAccount: String?
    public var postedAccount: String?
    public var mediaId: String?
    public var permalink: String?

    public init(keysConfigured: Bool = true, connected: Bool = false, accounts: [String] = [], expired: Bool = false) {
        self.keysConfigured = keysConfigured; self.connected = connected
        self.accounts = accounts; self.expired = expired
    }

    public var humanLines: [String] {
        var lines = ["keys: \(setupMessage ?? "configured")"]
        if !connected {
            lines.append("not connected (eday publish instagram connect)")
        } else if expired {
            lines.append("sign-in expired; reconnect (eday publish instagram connect)")
        } else {
            let days = daysLeft.map { " (\($0) days left\($0 < 7 ? ", reconnect soon" : ""))" } ?? ""
            if let account {
                lines.append("connected as @\(account)\(days)")
            } else if accounts.isEmpty {
                lines.append("connected\(days), but no Instagram professional account is linked to your Pages")
            } else {
                lines.append("connected\(days), no account selected: eday publish instagram connect --account <\(accounts.joined(separator: "|"))>")
            }
        }
        if let currentRender { lines.append("render: \(currentRender)") }
        if let renderMessage { lines.append("render: \(renderMessage)") }
        if let mediaId = mediaId ?? (postedAccount == nil ? nil : "") {
            lines.append("posted to @\(postedAccount ?? "unknown"): \(permalink ?? (mediaId.isEmpty ? "no permalink" : "media \(mediaId)"))")
        }
        switch lastAttempt {
        case .uploading: lines.append("upload interrupted; run it again to resume")
        case .processing: lines.append("Instagram is processing the upload; run it again to continue")
        case .publishAttempted, .unknownOutcome:
            lines.append("unknown outcome: Instagram may already have posted this. Check @\(attemptAccount ?? "your account").")
        case .done, nil: break
        }
        return lines
    }
}

public struct InstagramUploadResult: Codable, Sendable, Equatable {
    /// Nil when Instagram confirmed the post but its answer with the id was lost.
    public var mediaId: String?
    public var permalink: String?
    public var account: String

    public var humanLines: [String] {
        var lines = ["posted to @\(account)"]
        if let mediaId { lines.append("media: \(mediaId)") }
        lines.append(permalink ?? "no permalink available; check Instagram")
        return lines
    }
}

/// What `upload --dry-run` prints.
public struct InstagramUploadPlan: Codable, Sendable, Equatable {
    public var file: String
    public var bytes: Int64
    public var duration: Double
    public var version: Int
    public var account: String
    public var shareToFeed: Bool
    public var captionLength: Int
    public var note: String?

    public var humanLines: [String] {
        var lines = ["would post \(file) as a public Reel to @\(account)",
                     "v\(version), \(bytes / 1_000_000) MB, \(String(format: "%.1f", duration)) s",
                     "caption: \(captionLength) characters, feed: \(shareToFeed ? "yes" : "no")"]
        if let note { lines.append("note: \(note)") }
        return lines
    }
}
