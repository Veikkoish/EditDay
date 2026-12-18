import EditDayCore
import EditDayServices
import Foundation

/// Music catalog search plus the local download cache, for the app's music browser.
public struct MusicLibrary: Sendable {
    private let paths: EditDayPaths
    private let transport: any HTTPTransport

    public init(paths: EditDayPaths) { self.init(paths: paths, transport: URLSessionTransport()) }

    init(paths: EditDayPaths, transport: any HTTPTransport) { self.paths = paths; self.transport = transport }

    public var cacheDirectory: URL { MusicCache(paths: paths).directory }
    public func cacheUsage() -> (bytes: Int, files: Int) { MusicCache(paths: paths).usage() }
    @discardableResult public func clearCache() -> Int { MusicCache(paths: paths).clear() }

    public func search(_ query: String, genre: String? = nil) async throws(PipelineError) -> [CatalogTrack] {
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let ledger: UsageLedger
        do { ledger = UsageLedger(paths: paths, config: config, pricing: try Pricing.bundled()) } catch {
            throw .user("cannot load pricing.json: \(error)")
        }
        do { return try await OpenverseMusicClient(ledger: ledger, transport: transport).search(query, genre: genre) }
        catch { throw AssetSearch.map(error) }
    }

    /// Downloads the track once (explicit selection only) and returns the cached file.
    public func file(for track: CatalogTrack) async throws(PipelineError) -> URL {
        do { return try await MusicCache(paths: paths, transport: transport).fetch(track) }
        catch { throw AssetSearch.map(error) }
    }
}
