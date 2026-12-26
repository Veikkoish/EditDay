import Foundation

/// Safe read/write access to one project folder.
///
/// Every write takes `.lock` (`flock`), bumps `version`, snapshots `.history/NNNN-<command>.json`,
/// durably replaces `project.json` and appends `derived/activity.jsonl` (best-effort).
/// `save(_:expectedVersion:)` detects conflicts by version; `save(_:expectedVersion:expectedDigest:)` (see
/// `ProjectSnapshot`) also rejects a file whose bytes changed without a version bump.
public struct ProjectStore: Sendable {
    public static let projectFileName = "project.json"
    /// Subfolders created by `create(at:project:)` (ARCHITECTURE §3).
    public static let folderLayout = ["media", "derived", "derived/logs", ".history", "assets", "renders", "eval"]

    public let directory: URL
    /// How long `mutate`/`save` wait for a held lock before throwing `.locked`.
    public var lockTimeout: TimeInterval

    public init(directory: URL, lockTimeout: TimeInterval = 2) {
        self.directory = directory
        self.lockTimeout = lockTimeout
    }

    public var projectFile: URL { directory.appendingPathComponent(Self.projectFileName) }
    public var lockFile: URL { directory.appendingPathComponent(".lock") }
    public var historyDir: URL { directory.appendingPathComponent(".history", isDirectory: true) }
    public var activityFile: URL { directory.appendingPathComponent("derived/activity.jsonl") }

    /// One line of `derived/activity.jsonl`.
    public struct Activity: Codable, Sendable, Equatable {
        public var time: String
        public var command: String
        public var summary: String
        public var version: Int
        /// Who made it, when that was said: a message of the chat in the app. Absent for everything else.
        public var by: String?

        public init(time: String, command: String, summary: String, version: Int, by: String? = nil) {
            self.time = time; self.command = command; self.summary = summary; self.version = version; self.by = by
        }

        /// The environment variable that says it.
        public static let author = "EDITDAY_BY"
    }

    // MARK: - Create / load

    /// Creates the folder tree and writes `project` as version 0.
    @discardableResult
    public static func create(
        at directory: URL, project: Project, lockTimeout: TimeInterval = 2
    ) throws(StoreError) -> ProjectStore {
        let store = ProjectStore(directory: directory, lockTimeout: lockTimeout)
        if FileIO.exists(store.projectFile) { throw .alreadyExists(path: store.projectFile.path) }
        try FileIO.createDirectory(directory)
        for sub in folderLayout {
            try FileIO.createDirectory(directory.appendingPathComponent(sub, isDirectory: true))
        }
        let lock = try store.acquireLock()
        defer { lock.release() }
        store.sweepTempFiles()
        if FileIO.exists(store.projectFile) { throw .alreadyExists(path: store.projectFile.path) }
        var initial = project
        initial.version = 0
        try store.commit(initial, command: "create", summary: "created \(initial.id)")
        return store
    }

    public func load() throws(StoreError) -> Project {
        sweepTempFiles()
        return try ProjectCoding.decode(try FileIO.read(projectFile), path: projectFile.path)
    }

    // MARK: - Writes

    /// Locks, loads, applies `body` (which returns a one-line summary), bumps `version` and commits.
    /// If `body` throws, nothing is written; a non-`StoreError` becomes `.mutationFailed`. If `project.json` was
    /// hand-edited, the hand edit is committed first as its own version (see `recordExternalEdit`).
    /// `onFailure` runs under the same lock, to take back files `body` wrote.
    @discardableResult
    public func mutate(
        command: String, onFailure: () -> Void = {}, _ body: (inout Project) throws -> String
    ) throws(StoreError) -> Project {
        let lock = try acquireLock()
        defer { lock.release() }
        do throws(StoreError) {
            return try mutateLocked(command: command, body)
        } catch {
            onFailure()
            throw error
        }
    }

    private func mutateLocked(
        command: String, _ body: (inout Project) throws -> String
    ) throws(StoreError) -> Project {
        let (current, bytes) = try loadWithBytes()
        var project = current
        let summary: String
        do {
            summary = try body(&project)
        } catch let error as StoreError {
            throw error
        } catch {
            throw .mutationFailed(command: command, message: (error as? any LocalizedError)?.errorDescription ?? String(describing: error))
        }
        project.version = try recordExternalEdit(current, bytes: bytes) + 1
        try commit(project, command: command, summary: summary)
        return project
    }

    /// Writes `project` if the on-disk version equals `expectedVersion` (else `.conflict`).
    /// The saved project is returned with `version = expectedVersion + 1`, or `+ 2` if a hand edit of the file had
    /// to be committed first (see `recordExternalEdit`); read the version from the result.
    @discardableResult
    public func save(
        _ project: Project, expectedVersion: Int, command: String = "save", summary: String = "saved"
    ) throws(StoreError) -> Project {
        let lock = try acquireLock()
        defer { lock.release() }
        let (onDisk, bytes) = try loadWithBytes()
        guard onDisk.version == expectedVersion else {
            throw .conflict(expected: expectedVersion, found: onDisk.version)
        }
        var saved = project
        saved.version = try recordExternalEdit(onDisk, bytes: bytes) + 1
        try commit(saved, command: command, summary: summary)
        return saved
    }

    private func loadWithBytes() throws(StoreError) -> (Project, Data) {
        sweepTempFiles()
        let data = try FileIO.read(projectFile)
        return (try ProjectCoding.decode(data, path: projectFile.path), data)
    }

    /// Caller must hold the lock. If `bytes` (the current `project.json`, decoded as `current`) differ from the
    /// `.history` snapshot of its version, someone edited the file without bumping the version: commit that
    /// content as `external-edit` first, so the next write doesn't fold it in and undo can't drop it.
    /// Returns the version now on disk.
    func recordExternalEdit(_ current: Project, bytes: Data) throws(StoreError) -> Int {
        if let name = try historyFiles()[current.version],
           let snapshot = try? Data(contentsOf: historyDir.appendingPathComponent(name)), snapshot == bytes {
            return current.version
        }
        var recorded = current
        recorded.version = current.version + 1
        try commit(recorded, command: "external-edit", summary: "recorded hand edit of v\(current.version)")
        return recorded.version
    }

    // MARK: - History / activity

    /// Version → name of its `.history` snapshot (the newest file when a version has several: by modification
    /// date, then name length). The one lookup shared by writes, undo/redo and history listings.
    public func historyFiles() throws(StoreError) -> [Int: String] {
        let dir = historyDir
        // A project copied without its hidden files has no history yet.
        guard FileManager.default.fileExists(atPath: dir.path) else { return [:] }
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: dir.path) } catch {
            throw .io(path: dir.path, message: error.localizedDescription)
        }
        var byVersion: [Int: (name: String, date: Date)] = [:]
        for name in names where !name.hasPrefix(".") && name.hasSuffix(".json") {
            guard let dash = name.firstIndex(of: "-"), let version = Int(name[..<dash]) else { continue }
            let path = dir.appendingPathComponent(name).path
            let date = ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
            if let existing = byVersion[version], (existing.date, existing.name.count) > (date, name.count) { continue }
            byVersion[version] = (name, date)
        }
        return byVersion.mapValues(\.name)
    }

    /// `.history/NNNN-<command>.json` file name for a version and command.
    public static func historyFileName(version: Int, command: String) -> String {
        let padded = String(version).count >= 4
            ? String(version) : String(repeating: "0", count: 4 - String(version).count) + String(version)
        return "\(padded)-\(sanitize(command)).json"
    }

    /// Lowercases and reduces to `[a-z0-9-]`, collapsing runs of other characters into one `-`.
    public static func sanitize(_ command: String) -> String {
        var result = ""
        var lastWasDash = false
        for scalar in command.lowercased().unicodeScalars {
            let isAllowed = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
            if isAllowed {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "edit" : trimmed
    }

    /// Reads all activity entries (oldest first).
    public func activity() throws(StoreError) -> [Activity] {
        guard FileIO.exists(activityFile) else { return [] }
        let data = try FileIO.read(activityFile)
        var entries: [Activity] = []
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            do {
                entries.append(try JSONDecoder().decode(Activity.self, from: Data(line)))
            } catch {
                throw .decode(path: activityFile.path, message: ReadableDecoding.message(error))
            }
        }
        return entries
    }

    // MARK: - Internals

    func acquireLock() throws(StoreError) -> FileLock {
        try FileLock.acquire(at: lockFile, timeout: lockTimeout)
    }

    /// Removes crashed writers' temp files (older than 60 s) next to `project.json` and in `.history`.
    func sweepTempFiles() {
        FileIO.sweepTempFiles(in: directory)
        FileIO.sweepTempFiles(in: historyDir)
    }

    /// Caller must hold the lock. Order: history snapshot (never overwrites; `-2`, `-3`, … on
    /// collision) → atomic replace of `project.json` → activity line (best-effort).
    @discardableResult
    func commit(_ project: Project, command: String, summary: String) throws(StoreError) -> Data {
        let data = try ProjectCoding.encode(project)
        try writeHistorySnapshot(data, version: project.version, command: command)
        try FileIO.writeAtomically(data, to: projectFile)
        let entry = Activity(
            time: Date().formatted(.iso8601), command: command, summary: summary, version: project.version,
            by: ProcessInfo.processInfo.environment[Activity.author])
        // best-effort: the commit already happened; a failed activity append must not report failure.
        if let line = try? ProjectCoding.encodeLine(entry) {
            try? FileIO.appendLine(line, to: activityFile)
        }
        return data
    }

    /// Writes `.history/NNNN-<command>.json`, or `NNNN-<command>-2.json`, `-3`, … if taken.
    @discardableResult
    func writeHistorySnapshot(_ data: Data, version: Int, command: String) throws(StoreError) -> URL {
        let base = Self.historyFileName(version: version, command: command)
        let stem = String(base.dropLast(".json".count))
        do { try FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true) } catch {
            throw .io(path: historyDir.path, message: error.localizedDescription)
        }
        var attempt = 1
        while true {
            let name = attempt == 1 ? base : "\(stem)-\(attempt).json"
            let url = historyDir.appendingPathComponent(name)
            if try FileIO.writeAtomically(data, to: url, exclusive: true) { return url }
            attempt += 1
        }
    }
}
