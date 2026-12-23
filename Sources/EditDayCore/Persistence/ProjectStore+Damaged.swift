import Foundation

extension ProjectStore {
    /// Why `project.json` cannot be read, when its content is at fault (nil when it reads fine or is not there).
    /// Files from a newer app version are not damaged.
    public func damage() -> String? {
        do throws(StoreError) {
            _ = try ProjectCoding.decode(try FileIO.read(projectFile), path: projectFile.path)
            return nil
        } catch {
            guard case .decode(_, let message) = error else { return nil }
            return message
        }
    }

    /// The newest version in `.history` that can be read.
    public func lastReadableVersion() throws(StoreError) -> Int? {
        let files = try historyFiles()
        return files.keys.sorted(by: >).first { (try? snapshot($0, in: files)) != nil }
    }

    /// Replaces a damaged `project.json` with a version from `.history`: the latest one as it was, an older one as a new version.
    /// The damaged file is kept next to it.
    @discardableResult
    public func restoreDamaged(to version: Int) throws(StoreError) -> Project {
        let lock = try acquireLock()
        defer { lock.release() }
        guard damage() != nil else {
            throw .mutationFailed(command: "restore", message: "project.json can be read; nothing was changed")
        }
        let files = try historyFiles()
        var project = try snapshot(version, in: files)
        // The folder has the newest name.
        if let newest = files.keys.sorted(by: >).lazy.compactMap({ try? snapshot($0, in: files) }).first { project.title = newest.title }
        let kept = freeDamagedFile()
        do { try FileManager.default.copyItem(at: projectFile, to: kept) } catch {
            throw .io(path: kept.path, message: error.localizedDescription)
        }
        let latest = files.keys.max() ?? version
        if version == latest, let file = files[version] {
            try FileIO.writeAtomically(try FileIO.read(historyDir.appendingPathComponent(file)), to: projectFile)
            return project
        }
        project.version = latest + 1
        try commit(project, command: "revert", summary: "restored v\(version); the damaged project.json is kept as \(kept.lastPathComponent)")
        return project
    }

    private func snapshot(_ version: Int, in files: [Int: String]) throws(StoreError) -> Project {
        let url = historyDir.appendingPathComponent(files[version] ?? "")
        guard files[version] != nil else { throw .notFound(path: "version \(version) in \(historyDir.path)") }
        return try ProjectCoding.decode(try FileIO.read(url), path: url.path)
    }

    private func freeDamagedFile() -> URL {
        var number = 1
        while true {
            let url = directory.appendingPathComponent(number == 1 ? "project.damaged.json" : "project.damaged-\(number).json")
            if !FileIO.exists(url) { return url }
            number += 1
        }
    }
}
