import EditDayCore
import Foundation

/// Creates the projects folder and, once, moves projects from the old `~/Movies/EditDay` into it,
/// naming each folder after its title. Projects that are locked or whose name is taken stay where they are.
public struct MigrateProjects: Sendable {
    public var paths: EditDayPaths
    static let legacyDir = "~/Movies/EditDay"

    public init(paths: EditDayPaths) { self.paths = paths }

    /// Returns the new folders of the projects that moved.
    @discardableResult
    public func run() throws(PipelineError) -> [URL] {
        // A custom EDITDAY_HOME (tests, snapshots) must never touch the real user's projects.
        let standardHome = paths.userHome.appendingPathComponent(".editday").standardizedFileURL.path
        guard paths.home.standardizedFileURL.path == standardHome else { return [] }
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let root = config.projectsURL(paths: paths)
        try wrapStore { () throws(StoreError) in
            do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) } catch {
                throw StoreError.io(path: root.path, message: error.localizedDescription)
            }
        }
        guard config.projectsDir == Config.defaultProjectsDir else { return [] }
        let legacy = paths.expand(Self.legacyDir)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: legacy.path)) ?? []
        var moved: [URL] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let source = legacy.appendingPathComponent(name, isDirectory: true)
            guard let project = try? ProjectStore(directory: source).load(),
                  let folder = ProjectFolder.name(for: project.title) else { continue }
            let target = root.appendingPathComponent(folder, isDirectory: true)
            guard (try? RenameProject.move(source, to: target, lockTimeout: 0)) != nil else { continue }
            try wrapStore { () throws(StoreError) in try ActiveProject.relocate(from: source, to: target, paths: paths) }
            moved.append(target)
            // Pins the title: undo or revert past an older rename must not break the folder match.
            _ = try wrapStore { () throws(StoreError) in
                try ProjectStore(directory: target).mutate(command: RenameProject.command) { _ in "Moved to \(folder)" }
            }
        }
        return moved
    }
}
