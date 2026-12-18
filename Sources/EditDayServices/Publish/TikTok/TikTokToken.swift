import CryptoKit
import EditDayCore
import Foundation

/// TikTok's PKCE variant: the challenge is the lowercase hex SHA-256 of the verifier.
public enum TikTokPKCE {
    public static func challenge(for verifier: String) -> String {
        SHA256.hash(data: Data(verifier.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The saved TikTok sign-in. Printing it never shows the tokens.
public struct TikTokToken: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public var access: String
    public var expiry: Date
    public var refresh: String
    public var refreshExpiry: Date
    public var openId: String
    public var displayName: String
    public var scopes: [String]

    public init(access: String, expiry: Date, refresh: String, refreshExpiry: Date, openId: String,
                displayName: String, scopes: [String]) {
        self.access = access; self.expiry = expiry; self.refresh = refresh; self.refreshExpiry = refreshExpiry
        self.openId = openId; self.displayName = displayName; self.scopes = scopes
    }

    public var description: String { "TikTokToken(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public static func store(paths: EditDayPaths) -> SecretFileStore<TikTokToken> {
        SecretFileStore(file: paths.secretsDir.appendingPathComponent("tiktok-token.json"))
    }

    public static func lockFile(paths: EditDayPaths) -> URL {
        paths.secretsDir.appendingPathComponent("tiktok-token.lock")
    }
}

/// The capability URL of one inbox upload. https only.
public struct TikTokUploadURL: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    let value: String

    public init?(_ string: String) {
        guard let components = URLComponents(string: string), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.url != nil else { return nil }
        value = string
    }

    public init(from decoder: any Decoder) throws {
        let string = try decoder.singleValueContainer().decode(String.self)
        guard let valid = TikTokUploadURL(string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "invalid upload URL"))
        }
        self = valid
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    public var description: String { "TikTokUploadURL(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
