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

    /// Every allowed license (CC0, public domain, CC BY) permits commercial use on any platform.
    public static let platforms = ["youtube", "instagram", "tiktok"]
}

public struct CatalogPage: Sendable, Equatable {
    public var tracks: [CatalogTrack]
    public var nextPage: Int?
}

/// Openverse audio search (no key; recorded at $0). Aggregates Jamendo, Freesound and Wikimedia Commons.
///
/// Only CC0, public domain and CC BY are returned. Share-alike, non-commercial and no-derivatives tracks are
/// dropped because a music bed in a monetised video is an adaptation of the work.
public struct OpenverseMusicClient: Sendable {
    static let endpoint = "https://api.openverse.org/v1/audio/"
    static let allowedLicenses: Set<String> = ["cc0", "pdm", "by"]
    static let playableTypes: Set<String> = ["mp3", "mp32", "wav", "flac", "m4a", "aac"]
    private let request: MeteredRequest

    public init(ledger: UsageLedger, project: String? = nil, transport: any HTTPTransport = URLSessionTransport()) {
        request = MeteredRequest(
            transport: transport, ledger: ledger, project: project, service: "openverse.search", unit: "call", name: "openverse")
    }

    public func search(_ query: String, genre: String? = nil, artist: String? = nil,
                       limit: Int = 20) async throws(SearchError) -> [CatalogTrack] {
        let page = try await searchPage(query, genre: genre, artist: artist, page: 1)
        return Array(page.tracks.prefix(max(0, limit)))
    }

    /// The server's next URL is never followed. Page requests always use the fixed endpoint.
    public func searchPage(_ query: String, genre: String? = nil, artist: String? = nil,
                           page: Int = 1) async throws(SearchError) -> CatalogPage {
        let number = min(10_000, max(1, page))
        let text = [query, genre ?? ""].joined(separator: " ").trimmingCharacters(in: .whitespaces)
        var parameters = [("category", "music"), ("license_type", "commercial"), ("page_size", "20"),
                          ("page", String(number))]
        if !text.isEmpty { parameters.insert(("q", text), at: 0) }
        if let artist = artist?.trimmingCharacters(in: .whitespaces), !artist.isEmpty { parameters.append(("creator", artist)) }
        let body = try request.decode(Response.self, from: try await request.get(Self.endpoint, query: parameters))
        return CatalogPage(tracks: (body.results ?? []).compactMap(Self.track),
                           nextPage: body.next != nil && number < 10_000 ? number + 1 : nil)
    }

    static func track(_ r: Response.Result) -> CatalogTrack? {
        guard let id = r.id, let license = r.license?.lowercased(), allowedLicenses.contains(license),
              let type = r.filetype?.lowercased(), playableTypes.contains(type),
              let raw = r.url, let url = URL(string: raw), AssetDownloader.isAllowed(url) else { return nil }
        let version = r.license_version.map { " " + $0 } ?? ""
        let label = license == "cc0" ? "CC0" : license == "pdm" ? "Public Domain" : "CC BY" + version
        let artist = r.creator ?? ""
        let title = r.title ?? "Untitled"
        let page = r.foreign_landing_url.flatMap(URL.init(string:))
        let credit = license == "by"
            ? "Music: \"\(title)\"" + (artist.isEmpty ? "" : " by \(artist)") + " (\(label))" + (page.map { " " + $0.absoluteString } ?? "")
            : ""
        return CatalogTrack(
            id: id, title: title, artist: artist, genres: r.genres ?? [], duration: Double(r.duration ?? 0) / 1000,
            url: url, pageURL: page, license: label, credit: credit, source: r.source ?? "openverse",
            fileExtension: type.hasPrefix("mp3") ? "mp3" : type)
    }

    struct Response: Decodable {
        struct Result: Decodable {
            var id: String?
            var title: String?
            var creator: String?
            var url: String?
            var foreign_landing_url: String?
            var license: String?
            var license_version: String?
            var filetype: String?
            var source: String?
            var duration: Int?
            var genres: [String]?
        }
        var results: [Result]?
        var next: String?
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
        let id = String(track.id.filter { $0.isLetter || $0.isNumber }.prefix(8))
        return (title.isEmpty ? "track" : String(title.prefix(60))) + " [" + id + "]." + track.fileExtension
    }
}
