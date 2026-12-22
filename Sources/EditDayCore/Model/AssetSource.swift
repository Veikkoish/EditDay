import Foundation

/// Provenance sidecar of a project asset, stored next to it as `<asset>.source.json` (ADR 0016).
public struct AssetSource: Codable, Sendable, Equatable {
    /// `local` for inbox / user files, else the search service (brave, openverse, wikipedia, giphy).
    public var service: String
    public var url: String?
    public var pageURL: String?
    public var license: String?
    public var attribution: String?
    public var query: String?
    public var fetched: Date?

    public init(service: String, url: String? = nil, pageURL: String? = nil, license: String? = nil,
                attribution: String? = nil, query: String? = nil, fetched: Date? = nil) {
        self.service = service; self.url = url; self.pageURL = pageURL; self.license = license
        self.attribution = attribution; self.query = query; self.fetched = fetched
    }

    public static func sidecarURL(for asset: URL) -> URL {
        asset.deletingLastPathComponent().appendingPathComponent(asset.lastPathComponent + ".source.json")
    }

    /// What was noted when `asset` was downloaded; nil for a file without a readable note.
    public static func load(for asset: URL) -> AssetSource? {
        guard let data = try? Data(contentsOf: sidecarURL(for: asset)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AssetSource.self, from: data)
    }
}
