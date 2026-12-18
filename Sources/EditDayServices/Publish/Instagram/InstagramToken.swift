import EditDayCore
import Foundation

/// A Facebook Page with a linked Instagram professional account. Printing it never shows the Page token.
public struct InstagramAccount: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public var pageId: String
    public var pageName: String
    public var pageToken: String
    public var igUserId: String
    public var username: String

    public init(pageId: String, pageName: String, pageToken: String, igUserId: String, username: String) {
        self.pageId = pageId; self.pageName = pageName; self.pageToken = pageToken
        self.igUserId = igUserId; self.username = username
    }

    public var description: String { "InstagramAccount(@\(username))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The saved Instagram sign-in: a long-lived user token and the accounts it can post to.
public struct InstagramToken: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public var userToken: String
    public var expiresAt: Date
    public var accounts: [InstagramAccount]
    public var selectedUserId: String?

    public init(userToken: String, expiresAt: Date, accounts: [InstagramAccount], selectedUserId: String? = nil) {
        self.userToken = userToken; self.expiresAt = expiresAt
        self.accounts = accounts; self.selectedUserId = selectedUserId
    }

    public var selected: InstagramAccount? {
        accounts.first { $0.igUserId == selectedUserId }
    }

    /// Whole days until the user token expires; negative once it has.
    public func daysLeft(now: Date = Date()) -> Int {
        Int((expiresAt.timeIntervalSince(now) / 86_400).rounded(.down))
    }

    public var description: String { "InstagramToken(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public static func store(paths: EditDayPaths) -> SecretFileStore<InstagramToken> {
        SecretFileStore(file: paths.secretsDir.appendingPathComponent("instagram-token.json"))
    }
}

/// The rupload capability URL of one container. Only https on rupload.facebook.com is accepted, because the
/// access token is sent to it.
public struct InstagramUploadURI: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    let value: String

    public init?(_ string: String) {
        guard let components = URLComponents(string: string), components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "rupload.facebook.com",
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443, components.url != nil else { return nil }
        value = string
    }

    public init(from decoder: any Decoder) throws {
        let string = try decoder.singleValueContainer().decode(String.self)
        guard let valid = InstagramUploadURI(string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "invalid upload URI"))
        }
        self = valid
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    public var description: String { "InstagramUploadURI(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
