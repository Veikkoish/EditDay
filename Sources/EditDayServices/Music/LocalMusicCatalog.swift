import Foundation

/// Reads audio filenames from the user's folder without copying or changing the originals.
public struct LocalMusicCatalog: Sendable {
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/soundtracks", isDirectory: true)
    }

    private static let extensions: Set<String> = ["mp3", "wav", "m4a", "aac", "flac", "aiff", "aif", "caf"]
    public let directory: URL

    public init(directory: URL = Self.defaultDirectory) { self.directory = directory }

    public func searchPage(_ query: String, page: Int = 1) -> CatalogPage {
        Self.page(scan(query), number: page)
    }

    /// Scan once so callers can page a stable snapshot without re-enumerating the folder.
    public func scan(_ query: String) -> CatalogPage {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard FileManager.default.fileExists(atPath: directory.path),
              let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles]) else {
            return CatalogPage(tracks: [], nextPage: nil, notes: ["Local folder is unavailable: " + directory.path])
        }
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        var tracks: [CatalogTrack] = []
        for case let file as URL in files {
            guard Self.extensions.contains(file.pathExtension.lowercased()),
                  let values = try? file.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  FileManager.default.isReadableFile(atPath: file.path) else { continue }
            let title = file.deletingPathExtension().lastPathComponent
            let searchable = title.replacingOccurrences(of: "-", with: " ").lowercased()
            guard terms.allSatisfy({ searchable.contains($0) }) else { continue }
            tracks.append(CatalogTrack(id: "local:" + file.standardizedFileURL.path, title: title, artist: "", genres: [],
                                       duration: 0, url: file, pageURL: nil, license: "Permission unverified",
                                       credit: "", source: "local", fileExtension: file.pathExtension.lowercased()))
        }
        tracks.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return CatalogPage(tracks: tracks, nextPage: nil)
    }

    public static func page(_ snapshot: CatalogPage, number page: Int) -> CatalogPage {
        let tracks = snapshot.tracks
        let number = min(10_000, max(1, page))
        let start = min(tracks.count, (number - 1) * 20)
        let end = min(tracks.count, start + 20)
        return CatalogPage(tracks: Array(tracks[start..<end]), nextPage: end < tracks.count ? number + 1 : nil,
                           notes: snapshot.notes)
    }
}
