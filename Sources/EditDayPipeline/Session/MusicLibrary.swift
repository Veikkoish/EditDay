import EditDayCore
import EditDayServices
import Foundation

/// Search over the user's local music folder (default `~/Movies/soundtracks`). Nothing is downloaded or copied.
public struct MusicLibrary: Sendable {
    public init() {}

    /// The default music folder.
    public static var defaultFolder: String { LocalMusicCatalog.defaultDirectory.path }

    /// `path` with `~` expanded; blank falls back to the default folder.
    public static func folder(_ path: String) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return LocalMusicCatalog.defaultDirectory }
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true)
    }

    public func search(_ query: String, folder: String = "", page: Int = 1) -> CatalogPage {
        LocalMusicCatalog(directory: Self.folder(folder)).searchPage(query, page: page)
    }

    public func scan(_ query: String, folder: String = "") -> CatalogPage {
        LocalMusicCatalog(directory: Self.folder(folder)).scan(query)
    }

    public static func page(_ snapshot: CatalogPage, number: Int) -> CatalogPage {
        LocalMusicCatalog.page(snapshot, number: number)
    }

    /// Preserve the first occurrence of each catalog ID when appending pages.
    public static func merging(_ existing: [CatalogTrack], with incoming: [CatalogTrack]) -> [CatalogTrack] {
        var seen = Set<String>()
        return (existing + incoming).filter { seen.insert($0.id).inserted }
    }
}
