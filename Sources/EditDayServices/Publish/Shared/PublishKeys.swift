import EditDayCore
import Foundation

/// App keys for Instagram and TikTok: `Secrets` first, then `$EDITDAY_HOME/secrets/publish.env`.
public struct PublishKeys: Sendable {
    public static let metaAppID = "META_APP_ID"
    public static let metaAppSecret = "META_APP_SECRET"
    public static let metaConfigID = "META_CONFIG_ID"
    public static let tiktokClientKey = "TIKTOK_CLIENT_KEY"
    public static let tiktokClientSecret = "TIKTOK_CLIENT_SECRET"
    public static let tiktokSandboxMessage = "TIKTOK_SANDBOX_MESSAGE"

    public static let required = [metaAppID, metaAppSecret, tiktokClientKey, tiktokClientSecret]
    public static let optional = [metaConfigID, tiktokSandboxMessage]
    public static let all = [metaAppID, metaAppSecret, metaConfigID, tiktokClientKey, tiktokClientSecret, tiktokSandboxMessage]

    private let secrets: Secrets
    private let fileValues: [String: String]
    public let file: URL

    public init(paths: EditDayPaths, secrets: Secrets) {
        self.secrets = secrets
        file = paths.secretsDir.appendingPathComponent("publish.env")
        fileValues = (try? String(contentsOf: file, encoding: .utf8)).map(Secrets.parse) ?? [:]
    }

    public func value(for key: String) -> String? {
        secrets.value(for: key) ?? fileValues[key].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Where the key comes from, by name only; nil when it is missing.
    public func source(for key: String) -> String? {
        if let source = secrets.source(for: key) { return source.rawValue }
        return fileValues[key].map { !$0.isEmpty } == true ? "secrets/publish.env" : nil
    }

    public func require(_ key: String) throws(SocialError) -> String {
        guard let value = value(for: key) else {
            throw .setup("\(key) is not set. Add it to \(file.path) (or the environment).")
        }
        return value
    }
}
