import EditDayCore
import Foundation

/// The saved YouTube sign-in. Printing it never shows the tokens.
public struct YouTubeToken: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public var refreshToken: String
    public var accessToken: String
    public var expiresAt: Date
    public var scopes: [String]
    public var channelId: String?
    public var channelTitle: String?

    public init(refreshToken: String, accessToken: String, expiresAt: Date, scopes: [String],
                channelId: String? = nil, channelTitle: String? = nil) {
        self.refreshToken = refreshToken; self.accessToken = accessToken; self.expiresAt = expiresAt
        self.scopes = scopes; self.channelId = channelId; self.channelTitle = channelTitle
    }

    public var description: String { "YouTubeToken(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public struct TokenStore: Sendable {
    public let file: URL

    public init(paths: EditDayPaths) { file = paths.youtubeTokenFile }

    /// Nil when there is no token file or it can't be read.
    public func load() -> YouTubeToken? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(YouTubeToken.self, from: data)
    }

    public func save(_ token: YouTubeToken) throws(YouTubeError) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(token) else { throw .io("cannot encode the YouTube token") }
        try PrivateFile.write(data, to: file)
    }

    public func delete() throws(YouTubeError) {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { try FileManager.default.removeItem(at: file) } catch { throw .io("cannot delete \(file.path)") }
    }
}
