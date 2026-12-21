import Foundation

/// A project's folder is named exactly like its title, so it is easy to find in Finder.
public enum ProjectFolder {
    /// The folder name for `title`, or nil if no folder can carry it.
    /// Finder shows a POSIX `:` as `/`, so `/` maps to `:`; a literal `:` can't be shown and becomes `-`.
    public static func name(for title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "/", with: ":")
        guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 255,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return name
    }

    /// `title`, or `title 2`, `title 3`, … whose folder doesn't exist yet in `root`.
    public static func freeTitle(_ title: String, in root: URL) -> String? {
        var candidate = title
        var n = 2
        while let folder = name(for: candidate) {
            if !FileManager.default.fileExists(atPath: root.appendingPathComponent(folder).path) { return candidate }
            candidate = "\(title) \(n)"
            n += 1
        }
        return nil
    }
}
