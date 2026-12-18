import Foundation

extension ProjectStore {
    /// Copies the editing inputs into a new sibling project with independent history.
    public func duplicate(expectedID: String) throws -> URL {
        let lock = try acquireLock()
        defer { lock.release() }
        var snapshot = try load()
        guard snapshot.id == expectedID else { throw CocoaError(.fileReadUnknown) }
        let fm = FileManager.default
        let parent = directory.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".duplicate-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        snapshot.id = UUID().uuidString.lowercased()
        snapshot.title += " Copy"
        snapshot.publish = [:]
        for name in ["media", "assets", "derived", "script.md"] {
            let from = directory.appendingPathComponent(name)
            if fm.fileExists(atPath: from.path) {
                guard try from.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
                else { throw CocoaError(.fileReadUnsupportedScheme) }
                try fm.copyItem(at: from, to: stage.appendingPathComponent(name))
            }
        }
        for relativePath in ["derived/activity.jsonl", "derived/render.json"] {
            let item = stage.appendingPathComponent(relativePath)
            if fm.fileExists(atPath: item.path) { try fm.removeItem(at: item) }
        }
        _ = try ProjectStore.create(at: stage, project: snapshot)
        var suffix = 1
        var destination: URL
        repeat {
            let label = suffix == 1 ? " Copy" : " Copy " + String(suffix)
            destination = parent.appendingPathComponent(directory.lastPathComponent + label)
            suffix += 1
        } while fm.fileExists(atPath: destination.path)
        try fm.moveItem(at: stage, to: destination)
        return destination
    }
}
