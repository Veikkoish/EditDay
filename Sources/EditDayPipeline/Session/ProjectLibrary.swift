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
    public var unavailable: Bool? = nil
}

/// Project listing and the active-project marker (`$EDITDAY_HOME/active.json`).
public enum ProjectLibrary {
    public static func list(paths: EditDayPaths, projectsDir: URL? = nil) throws(PipelineError) -> [ProjectListing] {
        try discover(paths: paths, projectsDir: projectsDir).projects
    }

    public static func discover(paths: EditDayPaths, projectsDir: URL? = nil) throws(PipelineError)
        -> (projects: [ProjectListing], warning: String?) {
        let root = try ImportFiles.projectsRoot(projectsDir, paths: paths)
        var known = Set<String>()
        var warning: String?
        do {
            let history = try ActiveProject.remembered(paths)
            known = history.locations
            if history.damaged { warning = "Some entries in projects.jsonl are damaged. Reopen missing projects with Open Project." }
        } catch { warning = String(describing: error) }
        let active = (try? ActiveProject.load(paths: paths))??.url.standardizedFileURL.path
        if let active { known.insert(active) }
        let scanned = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let directories = known.union(scanned.map { $0.standardizedFileURL.path })
        let listings = directories.compactMap { path -> ProjectListing? in
            let dir = URL(fileURLWithPath: path, isDirectory: true)
            guard let snap = try? ProjectStore(directory: dir).loadSnapshot() else {
                guard known.contains(path) else { return nil }
                return ProjectListing(projectId: "", title: dir.lastPathComponent, path: path,
                                      version: 0, modified: .distantPast, isActive: false, unavailable: true)
            }
            return ProjectListing(projectId: snap.project.id, title: snap.project.title, path: dir.path,
                                  version: snap.version, modified: snap.modified, isActive: dir.path == active)
        }
        return (listings.sorted { ($0.modified, $0.path) > ($1.modified, $1.path) }, warning)
    }

    /// Marks `directory` as the active project (the app calls this when it opens a project).
    public static func setActive(_ directory: URL, paths: EditDayPaths) throws(PipelineError) {
        _ = try wrapStore { () throws(StoreError) in try ProjectStore(directory: directory).load() }
        let path = directory.standardizedFileURL.path
        try wrapStore { () throws(StoreError) in try ActiveProject(path: path).save(paths: paths) }
    }
}
