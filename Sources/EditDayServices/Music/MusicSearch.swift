import Foundation

/// Searches each available catalog independently and keeps the remaining results on failure.
public struct MusicSearch: Sendable {
    private let secrets: Secrets
    private let ledger: UsageLedger
    private let transport: any HTTPTransport
    private let localDirectory: URL

    public init(secrets: Secrets, ledger: UsageLedger, transport: any HTTPTransport = URLSessionTransport(),
                localDirectory: URL = LocalMusicCatalog.defaultDirectory) {
        self.secrets = secrets; self.ledger = ledger; self.transport = transport; self.localDirectory = localDirectory
    }

    private struct Outcome: Sendable {
        var source: CatalogSource
        var page: CatalogPage?
        var note: String?
    }

    public func search(_ query: String, genre: String? = nil, artist: String? = nil,
                       source: CatalogSource? = nil, cursors: [CatalogSource: Int]? = nil) async -> CatalogPage {
        let sources = CatalogSource.allCases.filter { candidate in
            (source == nil || source == candidate) && (cursors == nil || cursors?[candidate] != nil)
        }
        let outcomes = await withTaskGroup(of: Outcome.self, returning: [Outcome].self) { group in
            for candidate in sources {
                let number = cursors?[candidate] ?? 1
                group.addTask { await searchSource(candidate, query: query, genre: genre, artist: artist, page: number) }
            }
            var results: [Outcome] = []
            for await result in group { results.append(result) }
            return results
        }
        var tracks: [CatalogTrack] = []
        var next: [CatalogSource: Int] = [:]
        var notes: [String] = []
        for source in sources {
            guard let outcome = outcomes.first(where: { $0.source == source }) else { continue }
            if let page = outcome.page {
                tracks = Self.merging(tracks, with: page.tracks)
                next[source] = page.nextPage
                notes.append(contentsOf: page.notes)
            }
            if let note = outcome.note { notes.append(note) }
        }
        return CatalogPage(tracks: tracks, nextPage: next.values.min(), nextSources: next, notes: notes)
    }

    private func searchSource(_ source: CatalogSource, query: String, genre: String?, artist: String?, page: Int) async -> Outcome {
        if let key = source.requiredKey, secrets.value(for: key) == nil {
            return Outcome(source: source, note: source.title + " is unavailable (\(key) is not set).")
        }
        let text = [query, genre, artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        do {
            let result: CatalogPage
            switch source {
            case .jamendo:
                result = try await JamendoMusicClient(secrets: secrets, ledger: ledger, transport: transport).searchPage(text, page: page)
            case .freesound:
                result = try await FreesoundClient(secrets: secrets, ledger: ledger, transport: transport).searchPage(text, page: page)
            case .local:
                result = LocalMusicCatalog(directory: localDirectory).searchPage(text, page: page)
            case .ccmixter:
                result = try await CCMixterClient(ledger: ledger, transport: transport).searchPage(text, page: page)
            }
            return Outcome(source: source, page: result)
        } catch {
            return Outcome(source: source, note: source.title + ": " + error.message)
        }
    }

    /// Match identical audio URLs or matching title and artist across catalogs.
    public static func merging(_ existing: [CatalogTrack], with incoming: [CatalogTrack]) -> [CatalogTrack] {
        var ids = Set<String>(), urls = Set<URL>(), names = Set<String>()
        var result: [CatalogTrack] = []
        for track in existing + incoming {
            let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let name = artist.isEmpty || title.isEmpty ? nil : artist + "\u{1f}" + title
            guard !ids.contains(track.id), !urls.contains(track.url), name.map({ !names.contains($0) }) ?? true else { continue }
            ids.insert(track.id); urls.insert(track.url)
            if let name { names.insert(name) }
            result.append(track)
        }
        return result
    }
}
