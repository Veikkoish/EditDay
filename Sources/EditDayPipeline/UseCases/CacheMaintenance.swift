import EditDayCore
import Foundation

/// Maintenance touches only EDITDAY_HOME/cache, never project media or history.
public struct CacheMaintenance: Sendable {
    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    public func bytes() -> Int64 {
        guard let files = FileManager.default.enumerator(at: paths.cacheDir,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], options: .skipsHiddenFiles) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    public func clear() throws(PipelineError) {
        guard FileManager.default.fileExists(atPath: paths.cacheDir.path) else { return }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: paths.cacheDir, includingPropertiesForKeys: nil)
            for file in files { try FileManager.default.removeItem(at: file) }
        } catch { throw .user("Could not clear the cache: " + error.localizedDescription) }
    }
}
