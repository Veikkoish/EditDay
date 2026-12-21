import EditDayCore
import Foundation

/// Renames a project: its title and its folder together. The project id does not change.
public struct RenameProject: Sendable {
    /// History command name; undo and revert don't take the title back past it (the folder has moved).
    static let command = "rename-project"
    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    /// Returns the project's folder after the rename.
    @discardableResult
    public func run(directory: URL, title: String) throws(PipelineError) -> URL {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let folder = ProjectFolder.name(for: title) else { throw .user("invalid project name '\(title)'") }
        let source = directory.standardizedFileURL
        let target = source.deletingLastPathComponent().appendingPathComponent(folder, isDirectory: true)
        let moves = folder != source.lastPathComponent
        if moves { try Self.move(source, to: target) }
        do {
            _ = try wrapStore { () throws(StoreError) in
                try ProjectStore(directory: moves ? target : source).mutate(command: Self.command) {
                    $0.title = title
                    return "Renamed project"
                }
            }
        } catch {
            if moves { try? Self.move(target, to: source) }
            throw error
        }
        if moves {
            try wrapStore { () throws(StoreError) in try ActiveProject.relocate(from: source, to: target, paths: paths) }
        }
        return moves ? target : source
    }

    /// Moves a project folder while holding its lock. Never replaces another folder.
    static func move(_ source: URL, to target: URL, lockTimeout: TimeInterval = 2) throws(PipelineError) {
        let lock = try wrapStore { () throws(StoreError) in
            try ProjectStore(directory: source, lockTimeout: lockTimeout).acquireExclusive()
        }
        defer { lock.release() }
        // A case-only rename ("demo" → "Demo") finds itself on a case-insensitive volume.
        let sameFolder = fileID(source) != nil && fileID(source) == fileID(target)
        let result = sameFolder
            ? rename(source.path, target.path)
            : renamex_np(source.path, target.path, UInt32(RENAME_EXCL))
        guard result == 0 else {
            if errno == EEXIST { throw .store(.alreadyExists(path: target.path)) }
            throw .store(.io(path: target.path, message: String(cString: strerror(errno))))
        }
    }

    private static func fileID(_ url: URL) -> UInt64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
    }
}
