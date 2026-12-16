import EditDayCore
import Foundation

/// One project for the sidebar.
public struct ProjectListing: Codable, Sendable, Equatable, Identifiable {
    /// Absolute folder path (unique).
    public var id: String { path }
    public var projectId: String
    public var title: String
    public var path: String
    public var version: Int
    /// `project.json` modification time.
    public var modified: Date
    public var isActive: Bool
}

/// Project listing and the active-project marker (`$EDITDAY_HOME/active.json`).
public enum ProjectLibrary {
    /// Projects in `projectsDir` (default: config projectsDir) plus the active project if it lives elsewhere,
    /// newest first. Unreadable folders are skipped. Blocking reads: call off the main actor.
    public static func list(paths: EditDayPaths, projectsDir: URL? = nil) throws(PipelineError) -> [ProjectListing] {
        let root = try ImportFiles.projectsRoot(projectsDir, paths: paths)
        let active = (try? ActiveProject.load(paths: paths))??.url.standardizedFileURL.path
        var dirs = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.standardizedFileURL }
        if let active, !dirs.contains(where: { $0.path == active }) {
            dirs.append(URL(fileURLWithPath: active, isDirectory: true))
        }
        let listings = dirs.compactMap { dir -> ProjectListing? in
            guard let snap = try? ProjectStore(directory: dir).loadSnapshot() else { return nil }
            return ProjectListing(projectId: snap.project.id, title: snap.project.title, path: dir.path,
                                  version: snap.version, modified: snap.modified, isActive: dir.path == active)
        }
        return listings.sorted { ($0.modified, $0.path) > ($1.modified, $1.path) }
    }

    /// Marks `directory` as the active project (the app calls this when it opens a project).
    public static func setActive(_ directory: URL, paths: EditDayPaths) throws(PipelineError) {
        let path = directory.standardizedFileURL.path
        try wrapStore { () throws(StoreError) in try ActiveProject(path: path).save(paths: paths) }
    }
}
