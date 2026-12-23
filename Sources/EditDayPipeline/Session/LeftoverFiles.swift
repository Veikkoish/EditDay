import Darwin
import Foundation

/// Half-made files of work that was cut off (a crash, quitting during an export). Every renderer writes to a hidden file next to
/// its result and renames it when it is done, so what is left is never used again, and an export can be hundreds of MB.
enum LeftoverFiles {
    private static let folders = ["renders", "media", "media/reversed", "assets/motion", "assets/audio", "derived", "derived/audio", MatteCache.folder]
    /// Work under way writes all the time.
    static let age: TimeInterval = 3600

    /// Best effort. Only touches files with the exact form of name the renderers use, in the project's own folders.
    @discardableResult
    static func sweep(projectDir: URL, now: Date = Date()) -> [String] {
        // `.export-<UUID>.mp4`, `.<name>.partial-<UUID>.mov`, `.<UUID>.wav`, … and the system's own `<that>.sb-…` beside it.
        guard let staging = try? Regex(#"\.(?:export-|timeline-|.+\.partial-|.+\.)?([0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12})\.[a-z0-9]{2,4}(?:\.sb-.+)?"#,
                                       as: (Substring, Substring).self) else { return [] }
        let fm = FileManager.default, keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey]
        var removed: [String] = []
        for name in folders {
            let folder = projectDir.appendingPathComponent(name, isDirectory: true)
            // A link leads out of the project.
            guard folder.resolvingSymlinksInPath().path == projectDir.resolvingSymlinksInPath().appendingPathComponent(name).path,
                  let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { continue }
            var jobs: [Substring: (files: [URL], newest: Date)] = [:]
            for file in files {
                guard let id = file.lastPathComponent.wholeMatch(of: staging)?.output.1, let values = try? file.resourceValues(forKeys: keys),
                      values.isRegularFile == true, let changed = values.contentModificationDate else { continue }
                let job = jobs[id] ?? ([], .distantPast)
                jobs[id] = (job.files + [file], max(job.newest, changed))
            }
            // An export that slept with the Mac is old, but not left over.
            for job in jobs.values where now.timeIntervalSince(job.newest) > age && !job.files.contains(where: isOpen) {
                for file in job.files where (try? fm.removeItem(at: file)) != nil { removed.append(name + "/" + file.lastPathComponent) }
            }
        }
        return removed.sorted()
    }

    /// Whether a program of this user has the file open. The lookup fails when some other program ends in the middle of it; if it
    /// keeps failing the file counts as open, and a later sweep takes it.
    private static func isOpen(_ file: URL) -> Bool {
        var pids = [pid_t](repeating: 0, count: 64)
        let size = Int32(pids.count * MemoryLayout<pid_t>.stride)
        for _ in 0..<20 {
            let found = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, file.path, 0, &pids, size)
            if found >= 0 { return found > 0 }
        }
        return true
    }
}
