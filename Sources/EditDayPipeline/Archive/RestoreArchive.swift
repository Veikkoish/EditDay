import EditDayCore
import Foundation

/// Unpacks an archived project next to the others. The archive stays.
public struct RestoreArchive: Sendable {
    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    /// Returns the project's folder. A second project of the same name gets a number, in its title too.
    public func run(_ archive: URL, projectsDir: URL? = nil) async throws -> URL {
        let root = try ImportFiles.projectsRoot(projectsDir, paths: paths)
        let stage = try ProjectArchives.makeStage(root)
        defer { try? FileManager.default.removeItem(at: stage) }
        try await ProjectArchives.run("/usr/bin/tar", ["-xf", archive.path, "-C", stage.path], problem: "cannot unpack the archive")
        let folders = try FileManager.default.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
            .filter { FileManager.default.fileExists(atPath: ProjectStore(directory: $0).projectFile.path) }
        guard folders.count == 1, let project = folders.first else {
            throw PipelineError.user("\(archive.lastPathComponent) does not hold an EditDay project")
        }
        let title = try wrapStore { () throws(StoreError) in try ProjectStore(directory: project).load() }.title
        let target = root.appendingPathComponent(project.lastPathComponent, isDirectory: true)
        if !FileManager.default.fileExists(atPath: target.path) {
            try RenameProject.move(project, to: target)
            return target
        }
        guard let free = ProjectFolder.freeTitle(title, in: root), let name = ProjectFolder.name(for: free) else {
            throw PipelineError.user("invalid project name '\(title)'")
        }
        let numbered = root.appendingPathComponent(name, isDirectory: true)
        try RenameProject.move(project, to: numbered)
        return try RenameProject(paths: paths).run(directory: numbered, title: free)
    }
}
