import Foundation

/// `$EDITDAY_HOME/active.json`: the project open in the app (fb defaults to it).
public struct ActiveProject: Codable, Sendable, Equatable {
    /// Absolute path of the project directory.
    public var path: String
    public var setAt: Date

    /// `setAt` is truncated to whole seconds so it round-trips through ISO 8601.
    public init(path: String, setAt: Date = Date()) {
        self.path = path
        self.setAt = Date(timeIntervalSince1970: setAt.timeIntervalSince1970.rounded(.down))
    }

    enum CodingKeys: String, CodingKey { case path, setAt }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        let raw = try c.decode(String.self, forKey: .setAt)
        if let date = try? Date(raw, strategy: .iso8601) {
            setAt = date
        } else {
            setAt = try Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(setAt.formatted(.iso8601), forKey: .setAt)
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// Returns nil if no project is active.
    public static func load(paths: EditDayPaths) throws(StoreError) -> ActiveProject? {
        let url = paths.activeFile
        guard FileIO.exists(url) else { return nil }
        let data = try FileIO.read(url)
        do {
            return try JSONDecoder().decode(ActiveProject.self, from: data)
        } catch {
            throw .decode(path: url.path, message: String(describing: error))
        }
    }

    public func save(paths: EditDayPaths) throws(StoreError) {
        try FileIO.writeAtomically(try ProjectCoding.encodeCanonical(self), to: paths.activeFile)
    }

    public static func clear(paths: EditDayPaths) throws(StoreError) {
        let url = paths.activeFile
        guard FileIO.exists(url) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw .io(path: url.path, message: error.localizedDescription)
        }
    }
}
