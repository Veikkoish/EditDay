import Foundation

public enum CatalogSource: String, CaseIterable, Codable, Sendable {
    case local, jamendo, freesound, ccmixter

    public var title: String {
        switch self {
        case .jamendo: "Jamendo"
        case .freesound: "Freesound"
        case .local: "Local folder"
        case .ccmixter: "ccMixter"
        }
    }

    var requiredKey: String? {
        switch self {
        case .jamendo: "JAMENDO_CLIENT_ID"
        case .freesound: "FREESOUND_API_KEY"
        case .local, .ccmixter: nil
        }
    }
}

/// Accept exact Creative Commons license paths only.
enum CatalogLicense {
    static func parse(_ raw: String?) -> String? {
        guard let raw, let url = URL(string: raw),
              ["creativecommons.org", "www.creativecommons.org"].contains(url.host?.lowercased() ?? ""),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let parts = url.path.lowercased().split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        if parts[0] == "publicdomain", parts[1] == "zero" { return "CC0" }
        if parts[0] == "publicdomain", parts[1] == "mark" { return "Public Domain" }
        guard parts[0] == "licenses", parts[1] == "by", parts.count >= 3 else { return nil }
        return "CC BY " + parts[2]
    }

    static func credit(title: String, artist: String, license: String, page: URL?, effect: Bool = false) -> String {
        guard license.hasPrefix("CC BY ") else { return "" }
        return (effect ? "Sound: " : "Music: ") + "\"" + title + "\"" +
            (artist.isEmpty ? "" : " by " + artist) + " (" + license + ")" +
            (page.map { " " + $0.absoluteString } ?? "")
    }

    static func audioURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), AssetDownloader.isAllowed(url) else { return nil }
        return url
    }
}

public struct JamendoMusicClient: Sendable {
    private let secrets: Secrets
    private let request: MeteredRequest

    public init(secrets: Secrets, ledger: UsageLedger, transport: any HTTPTransport = URLSessionTransport()) {
        self.secrets = secrets
        request = MeteredRequest(transport: transport, ledger: ledger, service: "jamendo.search", unit: "call", name: "jamendo")
    }

    public func searchPage(_ query: String, page: Int = 1) async throws(SearchError) -> CatalogPage {
        guard let key = secrets.value(for: "JAMENDO_CLIENT_ID") else { throw .missingKey("JAMENDO_CLIENT_ID") }
        let number = min(10_000, max(1, page))
        var params = [("client_id", key), ("format", "json"), ("audioformat", "mp32"),
                      ("include", "licenses"), ("limit", "20"), ("offset", String((number - 1) * 20))]
        if !query.isEmpty { params.append(("search", query)) }
        let body = try request.decode(Response.self, from: try await request.get("https://api.jamendo.com/v3.0/tracks/", query: params))
        let rows = body.results ?? []
        return CatalogPage(tracks: rows.compactMap(Self.track), nextPage: rows.count == 20 && number < 10_000 ? number + 1 : nil)
    }

    static func track(_ r: Response.Row) -> CatalogTrack? {
        guard let id = r.id, let license = CatalogLicense.parse(r.license_ccurl),
              let url = CatalogLicense.audioURL(r.audio) else { return nil }
        let title = r.name ?? "Untitled"
        let artist = r.artist_name ?? ""
        let page = r.shareurl.flatMap(URL.init(string:))
        return CatalogTrack(id: "jamendo:" + id, title: title, artist: artist, genres: [], duration: r.duration ?? 0,
                            url: url, pageURL: page, license: license,
                            credit: CatalogLicense.credit(title: title, artist: artist, license: license, page: page),
                            source: "jamendo", fileExtension: "mp3")
    }

    struct Response: Decodable {
        struct Row: Decodable {
            var id: String?
            var name: String?
            var artist_name: String?
            var duration: Double?
            var license_ccurl: String?
            var audio: String?
            var shareurl: String?
        }
        var results: [Row]?
    }
}

public struct FreesoundClient: Sendable {
    private let secrets: Secrets
    private let request: MeteredRequest

    public init(secrets: Secrets, ledger: UsageLedger, transport: any HTTPTransport = URLSessionTransport()) {
        self.secrets = secrets
        request = MeteredRequest(transport: transport, ledger: ledger, service: "freesound.search", unit: "call", name: "freesound")
    }

    public func searchPage(_ query: String, page: Int = 1) async throws(SearchError) -> CatalogPage {
        guard let key = secrets.value(for: "FREESOUND_API_KEY") else { throw .missingKey("FREESOUND_API_KEY") }
        let number = min(10_000, max(1, page))
        let filter = "license:(\"https://creativecommons.org/publicdomain/zero/1.0/\" OR \"https://creativecommons.org/licenses/by/4.0/\" OR \"https://creativecommons.org/licenses/by/3.0/\")"
        let params = [("query", query), ("filter", filter), ("fields", "id,name,username,license,previews,duration,url,tags"),
                      ("page_size", "20"), ("page", String(number))]
        let body = try request.decode(Response.self, from: try await request.get(
            "https://freesound.org/apiv2/search/text/", query: params, headers: ["Authorization": "Token " + key]))
        return CatalogPage(tracks: (body.results ?? []).compactMap(Self.track),
                           nextPage: body.next != nil && number < 10_000 ? number + 1 : nil)
    }

    static func track(_ r: Response.Row) -> CatalogTrack? {
        guard let id = r.id, let license = CatalogLicense.parse(r.license),
              let url = CatalogLicense.audioURL(r.previews?["preview-hq-mp3"]) else { return nil }
        let title = r.name ?? "Untitled"
        let artist = r.username ?? ""
        let page = r.url.flatMap(URL.init(string:))
        return CatalogTrack(id: "freesound:" + String(id), title: title, artist: artist, genres: r.tags ?? [], duration: r.duration ?? 0,
                            url: url, pageURL: page, license: license,
                            credit: CatalogLicense.credit(title: title, artist: artist, license: license, page: page, effect: true),
                            source: "freesound", fileExtension: "mp3")
    }

    struct Response: Decodable {
        struct Row: Decodable {
            var id: Int?
            var name: String?
            var username: String?
            var license: String?
            var previews: [String: String]?
            var duration: Double?
            var url: String?
            var tags: [String]?
        }
        var results: [Row]?
        var next: String?
    }
}

public struct CCMixterClient: Sendable {
    private let request: MeteredRequest

    public init(ledger: UsageLedger, transport: any HTTPTransport = URLSessionTransport()) {
        request = MeteredRequest(transport: transport, ledger: ledger, service: "ccmixter.search", unit: "call", name: "ccMixter")
    }

    public func searchPage(_ query: String, page: Int = 1) async throws(SearchError) -> CatalogPage {
        let number = min(10_000, max(1, page))
        var params = [("format", "json"), ("dataview", "info"), ("limit", "20"), ("offset", String((number - 1) * 20))]
        if !query.isEmpty {
            params.append(contentsOf: [("t", "search_uploads"), ("search", query), ("search_type", "any")])
        }
        let body = try request.decode([Response].self, from: try await request.get("https://ccmixter.org/api/query", query: params))
        return CatalogPage(tracks: body.compactMap(Self.track), nextPage: body.count == 20 && number < 10_000 ? number + 1 : nil)
    }

    static func track(_ r: Response) -> CatalogTrack? {
        guard let id = r.upload_id, let license = CatalogLicense.parse(r.license_url),
              let url = r.files?.compactMap({ file -> URL? in
                  guard let url = CatalogLicense.audioURL(file.download_url), url.pathExtension.lowercased() == "mp3" else { return nil }
                  return url
              }).first else { return nil }
        let title = r.upload_name ?? "Untitled"
        let artist = r.user_real_name ?? r.user_name ?? ""
        let page = r.file_page_url.flatMap(URL.init(string:))
        return CatalogTrack(id: "ccmixter:" + id, title: title, artist: artist, genres: [], duration: 0,
                            url: url, pageURL: page, license: license,
                            credit: CatalogLicense.credit(title: title, artist: artist, license: license, page: page),
                            source: "ccmixter", fileExtension: "mp3")
    }

    struct Response: Decodable {
        struct File: Decodable { var download_url: String? }
        var upload_id: String?
        var upload_name: String?
        var user_name: String?
        var user_real_name: String?
        var license_url: String?
        var file_page_url: String?
        var files: [File]?
    }
}
