import EditDayCore
import Foundation

public struct OpenSummary: Codable, Sendable, Equatable {
    public var id: String
    public var path: String
    public var appPath: String?
    public var launched: Bool

    public var humanLines: [String] {
        ["active project: \(id) (\(path))", appPath.map { "EditDay.app: \($0)" } ?? "EditDay.app not found (CLI only)"]
    }
}

public struct OpenProject: Sendable {
    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    /// Sets the active project; never launches anything (eday does, when the app is found).
    public func run(nameOrPath: String?) throws(PipelineError) -> OpenSummary {
        let dir: URL
        if let nameOrPath, !nameOrPath.isEmpty {
            dir = try resolve(nameOrPath)
        } else {
            dir = try ProjectResolver.resolve(explicit: nil, paths: paths)
        }
        let project = try wrapStore { () throws(StoreError) in try ProjectStore(directory: dir).load() }
        let abs = dir.standardizedFileURL.path
        try wrapStore { () throws(StoreError) in try ActiveProject(path: abs).save(paths: paths) }
        return OpenSummary(id: project.id, path: abs, appPath: findApp()?.path, launched: false)
    }

    func resolve(_ nameOrPath: String) throws(PipelineError) -> URL {
        let fm = FileManager.default
        let isPathLike = nameOrPath.contains("/") || nameOrPath.hasPrefix("~") || nameOrPath.hasPrefix(".")
        if isPathLike {
            return paths.expand(nameOrPath)
        }
        let root = try wrapStore { () throws(StoreError) in try Config.load(paths: paths).projectsURL(paths: paths) }
        let named = root.appendingPathComponent(nameOrPath, isDirectory: true)
        if fm.fileExists(atPath: named.appendingPathComponent(ProjectStore.projectFileName).path) { return named }
        let cwdRelative = paths.expand(nameOrPath)
        if fm.fileExists(atPath: cwdRelative.appendingPathComponent(ProjectStore.projectFileName).path) { return cwdRelative }
        // The folder is named after the title; still accept the project id.
        let listed = try ProjectLibrary.list(paths: paths).filter { $0.unavailable != true }
        if let match = listed.first(where: { $0.title == nameOrPath }) ?? listed.first(where: { $0.projectId == nameOrPath }) {
            return URL(fileURLWithPath: match.path, isDirectory: true)
        }
        throw .store(.notFound(path: named.path))
    }

    /// Looks for EditDay.app in /Applications and ~/Applications.
    public func findApp() -> URL? {
        let candidates = [
            URL(fileURLWithPath: "/Applications/EditDay.app"),
            paths.userHome.appendingPathComponent("Applications/EditDay.app"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
