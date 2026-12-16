import Foundation

/// Brave image search (metered, `BRAVE_API_KEY`). The key travels in a header only.
public struct BraveSearchClient: MediaSearchClient {
    static let endpoint = "https://api.search.brave.com/res/v1/images/search"
    private let secrets: Secrets
    private let request: MeteredRequest

    public init(secrets: Secrets, ledger: UsageLedger, project: String?, transport: any HTTPTransport = URLSessionTransport()) {
        self.secrets = secrets
        self.request = MeteredRequest(
            transport: transport, ledger: ledger, project: project, service: "brave.search", unit: "query", name: "brave")
    }

    public func search(_ query: String, limit: Int) async throws(SearchError) -> [AssetCandidate] {
        guard let key = secrets.value(for: "BRAVE_API_KEY") else { throw .missingKey("BRAVE_API_KEY") }
        let data = try await request.get(
            Self.endpoint, query: [("q", query), ("count", String(limit)), ("safesearch", "strict")],
            headers: ["X-Subscription-Token": key])
        let body = try request.decode(Response.self, from: data)
        return (body.results ?? []).compactMap { r -> AssetCandidate? in
            guard let url = r.properties?.url, !url.isEmpty else { return nil }
            return AssetCandidate(
                id: url, service: "brave", title: r.title ?? "", url: url, thumbURL: r.thumbnail?.src, pageURL: r.url,
                width: r.properties?.width, height: r.properties?.height,
                license: "unknown (review before publishing)", attribution: r.source, mediaType: .photo)
        }.prefix(limit).map { $0 }
    }

    private struct Response: Decodable {
        struct Result: Decodable {
            struct Properties: Decodable { var url: String?; var width: Int?; var height: Int? }
            struct Thumbnail: Decodable { var src: String? }
            var title: String?
            var url: String?
            var source: String?
            var properties: Properties?
            var thumbnail: Thumbnail?
        }
        var results: [Result]?
    }
}
