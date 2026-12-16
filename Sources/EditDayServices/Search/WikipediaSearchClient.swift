import Foundation

/// Wikipedia media search: files on Wikimedia Commons (no key; recorded at $0).
public struct WikipediaSearchClient: MediaSearchClient {
    static let endpoint = "https://commons.wikimedia.org/w/api.php"
    private let request: MeteredRequest

    public init(ledger: UsageLedger, project: String?, transport: any HTTPTransport = URLSessionTransport()) {
        self.request = MeteredRequest(
            transport: transport, ledger: ledger, project: project, service: "wikipedia.search", unit: "call", name: "wikipedia")
    }

    public func search(_ query: String, limit: Int) async throws(SearchError) -> [AssetCandidate] {
        let data = try await request.get(Self.endpoint, query: [
            ("action", "query"), ("format", "json"), ("generator", "search"), ("gsrnamespace", "6"),
            ("gsrsearch", "filetype:bitmap \(query)"), ("gsrlimit", String(limit)),
            ("prop", "imageinfo"), ("iiprop", "url|size|extmetadata"), ("iiurlwidth", "1920"),
        ])
        let body = try request.decode(Response.self, from: data)
        let pages = (body.query?.pages ?? [:]).values.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        return pages.compactMap { p -> AssetCandidate? in
            guard let info = p.imageinfo?.first, let url = info.thumburl ?? info.url, !url.isEmpty else { return nil }
            let meta = info.extmetadata
            return AssetCandidate(
                id: p.title ?? url, service: "wikipedia",
                title: (p.title ?? "").replacingOccurrences(of: "File:", with: ""), url: url, thumbURL: info.thumburl,
                pageURL: info.descriptionurl, width: info.thumbwidth ?? info.width, height: info.thumbheight ?? info.height,
                license: Self.plain(meta?.LicenseShortName?.value), attribution: Self.plain(meta?.Artist?.value),
                mediaType: .photo)
        }.prefix(limit).map { $0 }
    }

    /// Commons metadata values are HTML fragments.
    static func plain(_ html: String?) -> String? {
        guard let html else { return nil }
        let text = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private struct Response: Decodable {
        struct Value: Decodable {
            var value: String?
            enum Keys: String, CodingKey { case value }
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: Keys.self)
                value = try? c.decode(String.self, forKey: .value)
            }
        }
        struct Meta: Decodable { var LicenseShortName: Value?; var Artist: Value? }
        struct Info: Decodable {
            var url: String?
            var thumburl: String?
            var descriptionurl: String?
            var width: Int?
            var height: Int?
            var thumbwidth: Int?
            var thumbheight: Int?
            var extmetadata: Meta?
        }
        struct Page: Decodable { var title: String?; var index: Int?; var imageinfo: [Info]? }
        struct Query: Decodable { var pages: [String: Page]? }
        var query: Query?
    }
}
