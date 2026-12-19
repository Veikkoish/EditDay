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

    public func search(_ query: String, genre: String? = nil, artist: String? = nil) async throws(PipelineError) -> [CatalogTrack] {
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let ledger: UsageLedger
        do { ledger = UsageLedger(paths: paths, config: config, pricing: try Pricing.bundled()) } catch {
            throw .user("cannot load pricing.json: \(error)")
        }
        do { return try await OpenverseMusicClient(ledger: ledger, transport: transport).search(query, genre: genre, artist: artist) }
        catch { throw AssetSearch.map(error) }
    }

    public func searchPage(_ query: String, genre: String? = nil, artist: String? = nil,
                           page: Int = 1) async throws(PipelineError) -> CatalogPage {
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let ledger: UsageLedger
        do { ledger = UsageLedger(paths: paths, config: config, pricing: try Pricing.bundled()) } catch {
            throw .user("cannot load pricing.json: \(error)")
        }
        do { return try await OpenverseMusicClient(ledger: ledger, transport: transport).searchPage(query, genre: genre, artist: artist, page: page) }
        catch { throw AssetSearch.map(error) }
    }

    /// Preserve the first occurrence of each catalog ID when appending pages.
    public static func merging(_ existing: [CatalogTrack], with incoming: [CatalogTrack]) -> [CatalogTrack] {
        var seen = Set<String>()
        return (existing + incoming).filter { seen.insert($0.id).inserted }
    }

    /// Downloads the track once (explicit selection only) and returns the cached file.
    public func file(for track: CatalogTrack) async throws(PipelineError) -> URL {
        do { return try await MusicCache(paths: paths, transport: transport).fetch(track) }
        catch { throw AssetSearch.map(error) }
    }
}

/// One creator in a result list.
public struct ArtistCount: Equatable, Sendable, Identifiable {
    public var name: String
    public var count: Int
    public var id: String { name }
}

extension MusicLibrary {
    /// Creators in `tracks`, most tracks first then alphabetical. Names differing only by case or surrounding
    /// spaces are one artist (first spelling wins); tracks without a creator are skipped.
    public static func artists(in tracks: [CatalogTrack]) -> [ArtistCount] {
        var counts: [String: ArtistCount] = [:]
        for track in tracks {
            let name = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            counts[key, default: ArtistCount(name: name, count: 0)].count += 1
        }
        return counts.values.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Tracks by `artist` (case-insensitive, exact name); nil or blank keeps everything.
    public static func filter(_ tracks: [CatalogTrack], artist: String?) -> [CatalogTrack] {
        guard let wanted = artist?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !wanted.isEmpty else { return tracks }
        return tracks.filter { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted }
    }
}
