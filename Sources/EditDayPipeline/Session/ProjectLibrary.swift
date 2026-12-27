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
    /// `project.json` is there but cannot be read; this version from its history can be restored.
    public var restorable: Int? = nil
}

/// Project listing and the active-project marker (`$EDITDAY_HOME/active.json`).
public enum ProjectLibrary {
    public static func list(paths: EditDayPaths, projectsDir: URL? = nil) throws(PipelineError) -> [ProjectListing] {
        try discover(paths: paths, projectsDir: projectsDir).projects
    }

    /// What the agent's conversations take on disk, and how many projects have some.
    public static func chatSize(paths: EditDayPaths, projectsDir: URL? = nil) -> (bytes: Int64, projects: Int) {
        let sizes = ((try? list(paths: paths, projectsDir: projectsDir)) ?? [])
            .map { ChatStore(projectDir: URL(fileURLWithPath: $0.path, isDirectory: true)).bytes() }.filter { $0 > 0 }
        return (sizes.reduce(0, +), sizes.count)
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
                if let damaged = damaged(dir) { return damaged }
                guard known.contains(path) else { return nil }
                return ProjectListing(projectId: "", title: dir.lastPathComponent, path: path,
                                      version: 0, modified: .distantPast, isActive: false, unavailable: true)
            }
            return ProjectListing(projectId: snap.project.id, title: snap.project.title, path: dir.path,
                                  version: snap.version, modified: snap.modified, isActive: dir.path == active)
        }
        return (listings.sorted { ($0.modified, $0.path) > ($1.modified, $1.path) }, warning)
    }

    /// The project in `directory` when its `project.json` cannot be read but its history can. Nil otherwise.
    public static func damaged(_ directory: URL) -> ProjectListing? {
        let store = ProjectStore(directory: directory)
        guard store.damage() != nil, let version = try? store.lastReadableVersion() else { return nil }
        let changed = (try? FileManager.default.attributesOfItem(atPath: store.projectFile.path))?[.modificationDate] as? Date
        return ProjectListing(projectId: "", title: directory.lastPathComponent, path: directory.path, version: version,
                              modified: changed ?? .distantPast, isActive: false, restorable: version)
    }

    /// Marks `directory` as the active project (the app calls this when it opens a project).
    public static func setActive(_ directory: URL, paths: EditDayPaths) throws(PipelineError) {
        _ = try wrapStore { () throws(StoreError) in try ProjectStore(directory: directory).load() }
        let path = directory.standardizedFileURL.path
        try wrapStore { () throws(StoreError) in try ActiveProject(path: path).save(paths: paths) }
    }
}
