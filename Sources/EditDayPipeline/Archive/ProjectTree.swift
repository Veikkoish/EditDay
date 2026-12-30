import EditDayCore
import Foundation

/// Every file and folder of a project, links followed, without locks and disposable preview files.
enum ProjectTree {
    struct Entry: Equatable {
        /// Relative to the project.
        var path: String
        /// The real file; elsewhere on disk when the project only links to it.
        var file: URL
        var isFolder: Bool
        var size: Int64
        var modified: Date?
    }

    static func read(_ directory: URL) throws -> [Entry] {
        var entries: [Entry] = []
        try walk(directory.resolvingSymlinksInPath(), at: "", inside: [], into: &entries)
        return entries
    }

    private static func walk(_ folder: URL, at prefix: String, inside parents: Set<String>, into entries: inout [Entry]) throws {
        let fm = FileManager.default
        guard !parents.contains(folder.path) else { throw PipelineError.user("“\(prefix)” links back to its own folder; the project cannot be archived") }
        for name in try fm.contentsOfDirectory(atPath: folder.path).sorted() {
            let path = prefix.isEmpty ? name : prefix + "/" + name
            if name == ".DS_Store" || name.hasSuffix(".lock") || path == "derived/preview-proxies" { continue }
            let file = folder.appendingPathComponent(name).resolvingSymlinksInPath()
            // A link that is still a link after resolving points to nothing. Leaving it out would lose footage.
            guard let attributes = try? fm.attributesOfItem(atPath: file.path),
                  attributes[.type] as? FileAttributeType != .typeSymbolicLink else {
                throw PipelineError.user("“\(path)” links to a file that is missing. Connect its drive or put it back, then archive again.")
            }
            let type = attributes[.type] as? FileAttributeType
            if type == .typeDirectory {
                entries.append(Entry(path: path, file: file, isFolder: true, size: 0, modified: nil))
                try walk(file, at: path, inside: parents.union([folder.path]), into: &entries)
            } else if type == .typeRegular {
                entries.append(Entry(path: path, file: file, isFolder: false, size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                                     modified: attributes[.modificationDate] as? Date))
            }
        }
    }

    /// Clones where the disk can, so this takes no space on the same disk.
    static func copy(_ entries: [Entry], to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        for entry in entries {
            try Task.checkCancellation()
            let target = directory.appendingPathComponent(entry.path)
            if entry.isFolder { try fm.createDirectory(at: target, withIntermediateDirectories: false) } else {
                try fm.copyItem(at: entry.file, to: target)
            }
        }
    }
}
