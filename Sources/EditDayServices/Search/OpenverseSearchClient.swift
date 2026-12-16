import Foundation

/// Openverse image search (no key; recorded at $0).
public struct OpenverseSearchClient: MediaSearchClient {
    static let endpoint = "https://api.openverse.org/v1/images/"
    private let request: MeteredRequest

    public init(ledger: UsageLedger, project: String?, transport: any HTTPTransport = URLSessionTransport()) {
        self.request = MeteredRequest(
            transport: transport, ledger: ledger, project: project, service: "openverse.search", unit: "call", name: "openverse")
    }

    public func search(_ query: String, limit: Int) async throws(SearchError) -> [AssetCandidate] {
        let data = try await request.get(Self.endpoint, query: [("q", query), ("page_size", String(min(limit, 20)))])
        let body = try request.decode(Response.self, from: data)
        return (body.results ?? []).compactMap { r -> AssetCandidate? in
            guard let url = r.url, !url.isEmpty else { return nil }
            let license = r.license.map { [$0.uppercased(), r.license_version].compactMap { $0 }.joined(separator: " ") }
            return AssetCandidate(
                id: r.id ?? url, service: "openverse", title: r.title ?? "", url: url, thumbURL: r.thumbnail,
                pageURL: r.foreign_landing_url, width: r.width, height: r.height, license: license,
                attribution: r.attribution ?? r.creator, mediaType: .photo)
        }.prefix(limit).map { $0 }
    }

    private struct Response: Decodable {
        struct Result: Decodable {
            var id: String?
            var title: String?
            var url: String?
            var thumbnail: String?
            var foreign_landing_url: String?
            var width: Int?
            var height: Int?
            var license: String?
            var license_version: String?
            var attribution: String?
            var creator: String?
        }
        var results: [Result]?
    }
}
