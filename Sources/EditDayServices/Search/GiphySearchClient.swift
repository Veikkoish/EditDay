import Foundation

/// GIPHY search (`GIPHY_API_KEY`, recorded in the ledger). Returns the mp4 rendition, so a GIF becomes a video.
/// The key is a query parameter of the API request only; it never appears in candidates or errors.
public struct GiphySearchClient: MediaSearchClient {
    static let endpoint = "https://api.giphy.com/v1/gifs/search"
    private let secrets: Secrets
    private let request: MeteredRequest

    public init(secrets: Secrets, ledger: UsageLedger, project: String?, transport: any HTTPTransport = URLSessionTransport()) {
        self.secrets = secrets
        self.request = MeteredRequest(
            transport: transport, ledger: ledger, project: project, service: "giphy.search", unit: "call", name: "giphy")
    }

    public func search(_ query: String, limit: Int) async throws(SearchError) -> [AssetCandidate] {
        guard let key = secrets.value(for: "GIPHY_API_KEY") else { throw .missingKey("GIPHY_API_KEY") }
        let data = try await request.get(
            Self.endpoint, query: [("api_key", key), ("q", query), ("limit", String(limit)), ("rating", "g")])
        let body = try request.decode(Response.self, from: data)
        return (body.data ?? []).compactMap { g -> AssetCandidate? in
            let original = g.images?.original
            guard let url = original?.mp4 ?? g.images?.original_mp4?.mp4, !url.isEmpty else { return nil }
            return AssetCandidate(
                id: g.id ?? url, service: "giphy", title: g.title ?? "", url: url, pageURL: g.url,
                width: original?.width.flatMap { Int($0) }, height: original?.height.flatMap { Int($0) },
                license: "GIPHY terms (review before publishing)",
                attribution: g.username.flatMap { $0.isEmpty ? nil : $0 }, mediaType: .video)
        }.prefix(limit).map { $0 }
    }

    private struct Response: Decodable {
        struct Item: Decodable {
            struct Images: Decodable {
                struct Rendition: Decodable { var mp4: String?; var width: String?; var height: String? }
                var original: Rendition?
                var original_mp4: Rendition?
            }
            var id: String?
            var title: String?
            var url: String?
            var username: String?
            var images: Images?
        }
        var data: [Item]?
    }
}
