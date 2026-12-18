import EditDayCore
import Foundation

/// The OAuth "Desktop app" client downloaded from Google Cloud.
public struct GoogleClientConfig: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var clientID: String
    public var clientSecret: String

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID
        self.clientSecret = clientSecret
    }

    public var description: String { "GoogleClientConfig(<redacted>)" }
    public var debugDescription: String { description }

    public static let envKey = "YOUTUBE_CLIENT_SECRET_FILE"

    public enum Presence: Sendable, Equatable {
        case found, missing, ambiguous
    }

    /// The configured client file. Looks only at names; never reads contents.
    public static func locate(paths: EditDayPaths, secrets: Secrets) -> (Presence, URL?) {
        if let custom = secrets.value(for: envKey) {
            let url = custom.hasPrefix("/") || custom.hasPrefix("~")
                ? paths.expand(custom) : paths.home.appendingPathComponent(custom).standardizedFileURL
            return FileManager.default.fileExists(atPath: url.path) ? (.found, url) : (.missing, url)
        }
        let dir = paths.secretsDir
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.resolvingSymlinksInPath().path)) ?? [])
            .filter { $0.hasPrefix("client_secret") && $0.hasSuffix(".json") }
        switch names.count {
        case 0: return (.missing, nil)
        case 1: return (.found, dir.appendingPathComponent(names[0]))
        default: return (.ambiguous, nil)
        }
    }

    public static func load(paths: EditDayPaths, secrets: Secrets) throws(YouTubeError) -> GoogleClientConfig {
        let (presence, url) = locate(paths: paths, secrets: secrets)
        switch presence {
        case .ambiguous:
            throw .setup("Several client_secret*.json files in \(paths.secretsDir.path): keep one or set \(envKey).")
        case .missing:
            if url != nil { throw .setup("\(envKey) points to a file that does not exist.") }
            throw .setup("No YouTube client credentials. Create a Desktop app OAuth client in Google Cloud and put its client_secret*.json in \(paths.secretsDir.path)")
        case .found:
            guard let url, let data = try? Data(contentsOf: url),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw .setup("The YouTube client credentials file is not readable JSON.")
            }
            if root["web"] != nil, root["installed"] == nil {
                throw .setup("That is a Web OAuth client. Create a Desktop app OAuth client in Google Cloud and use its JSON.")
            }
            guard let installed = root["installed"] as? [String: Any],
                  let id = installed["client_id"] as? String, !id.isEmpty,
                  let secret = installed["client_secret"] as? String, !secret.isEmpty else {
                throw .setup("The YouTube client credentials file has no installed.client_id/client_secret. Create a Desktop app OAuth client.")
            }
            return GoogleClientConfig(clientID: id, clientSecret: secret)
        }
    }
}
