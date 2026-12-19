import EditDayCore
import Foundation

/// A track from a public catalog. Metadata only: nothing is downloaded until `MusicCache.fetch`.
public struct CatalogTrack: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var genres: [String]
    public var duration: Double
    /// Streaming URL used for previews and, if the user adds the track, the one download.
    public var url: URL
    public var pageURL: URL?
    /// Short license label, e.g. "CC BY 4.0", "CC0".
    public var license: String
    /// Credit line to put in publishing descriptions. Empty when the license needs none.
    public var credit: String
    public var source: String
    public var fileExtension: String

    public var catalogSource: CatalogSource {
        if id.hasPrefix("local:") { return .local }
        if id.hasPrefix("jamendo:") { return .jamendo }
        if id.hasPrefix("freesound:") { return .freesound }
        if id.hasPrefix("ccmixter:") { return .ccmixter }
        return .ccmixter
    }

    public var isSoundEffect: Bool {
        catalogSource == .freesound || source.lowercased() == "freesound"
    }

    /// Every allowed license (CC0, public domain, CC BY) permits commercial use on any platform.
    public static let platforms = ["youtube", "instagram", "tiktok"]
}

public struct CatalogPage: Sendable, Equatable {
    public var tracks: [CatalogTrack]
    public var nextPage: Int?
    public var nextSources: [CatalogSource: Int]
    public var notes: [String]

    public init(tracks: [CatalogTrack], nextPage: Int?, nextSources: [CatalogSource: Int] = [:], notes: [String] = []) {
        self.tracks = tracks; self.nextPage = nextPage; self.nextSources = nextSources; self.notes = notes
    }
}

/// Local cache of tracks the user explicitly added. One file per track, never bulk-filled.
public struct MusicCache: Sendable {
    public static let maxBytes = 25_000_000
    public let directory: URL
    private let transport: any HTTPTransport

    public init(paths: EditDayPaths, transport: any HTTPTransport = URLSessionTransport()) {
        directory = paths.home.appendingPathComponent("cache/music", isDirectory: true)
        self.transport = transport
    }

    /// Returns the cached file, downloading it first if needed.
    public func fetch(_ track: CatalogTrack) async throws(SearchError) -> URL {
        if track.catalogSource == .local, track.url.isFileURL {
            guard FileManager.default.isReadableFile(atPath: track.url.path) else { throw .io("Local audio is unavailable") }
            return track.url
        }
        let file = directory.appendingPathComponent(Self.fileName(track))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard AssetDownloader.isAllowed(track.url) else { throw .badURL }
        var request = URLRequest(url: track.url)
        request.timeoutInterval = 120
        request.setValue(MeteredRequest.userAgent, forHTTPHeaderField: "User-Agent")
        let response = try await transport.send(request, maxBytes: Self.maxBytes)
        guard (200..<300).contains(response.status) else { throw .http(service: "music download", status: response.status) }
        guard !response.body.isEmpty, response.body.count <= Self.maxBytes else { throw .tooLarge(maxBytes: Self.maxBytes) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try response.body.write(to: file, options: .atomic)
        } catch { throw .io("cannot cache " + file.lastPathComponent + ": " + error.localizedDescription) }
        return file
    }

    /// Total bytes and file count currently cached.
    public func usage() -> (bytes: Int, files: Int) {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)) ?? []
        let bytes = urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return (bytes, urls.count)
    }

    /// Deletes every cached track. Tracks already added to a project are copies and are unaffected.
    @discardableResult
    public func clear() -> Int {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { (try? FileManager.default.removeItem(at: $0)) != nil }.count
    }

    static func fileName(_ track: CatalogTrack) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let title = String(track.title.unicodeScalars.filter(allowed.contains).map(Character.init)).trimmingCharacters(in: .whitespaces)
        let localID = track.id.split(separator: ":").last.map(String.init) ?? track.id
        let id = String(localID.filter { $0.isLetter || $0.isNumber }.prefix(8))
        return (title.isEmpty ? "track" : String(title.prefix(60))) + " [" + id + "]." + track.fileExtension
    }
}
