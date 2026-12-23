import EditDayCore
import Foundation

/// One `.history` snapshot, joined with its `derived/activity.jsonl` entry.
public struct HistoryEntry: Codable, Sendable, Equatable {
    public var version: Int
    public var command: String
    public var summary: String
    /// ISO 8601, from the activity log (nil if the log has no entry for this version).
    public var time: String?
    /// File name in `.history/`.
    public var file: String
}

/// Undo/redo availability derived from the shared history.
public struct HistoryState: Codable, Sendable, Equatable {
    /// Latest version in `.history`.
    public var head: Int
    /// The version whose content undo would restore.
    public var undoTarget: Int?
    /// The version whose content redo would restore.
    public var redoTarget: Int?
    public var canUndo: Bool { undoTarget != nil }
    public var canRedo: Bool { redoTarget != nil }

    public init(head: Int, undoTarget: Int?, redoTarget: Int?) {
        self.head = head; self.undoTarget = undoTarget; self.redoTarget = redoTarget
    }
}

/// History, undo/redo and revert over a project's `.history` snapshots (shared by `eday` and the app).
///
/// Undo/redo replay the history in version order: every ordinary command (including `revert`) pushes its
/// version on the undo stack and clears the redo stack; `undo` moves the top of the undo stack to the redo
/// stack; `redo` moves it back. The current content is always the snapshot of the undo stack's top, so
/// - undo writes the snapshot *below* the top as a new version (command `undo`),
/// - redo writes the redo stack's top as a new version (command `redo`),
/// - `revert(to: N)` writes snapshot N as a new version (command `revert`). "Revert to before entry V" is
///   `revert(to: V - 1)`.
/// - If `project.json` was hand-edited (bytes differ from its `.history` snapshot), the current content is first
///   committed as its own version (command `external-edit`), so the undo/revert never silently loses it; undo
///   then undoes the hand edit.
/// Because the stacks are derived from the files, they work across processes and across Claude/manual edits.
/// Every write goes through `ProjectStore.save(_:expectedVersion:expectedDigest:)` against the snapshot the
/// decision was made on, so a concurrent write turns into `.store(.conflict)` / `.store(.modifiedExternally)`
/// instead of a wrong restore. These calls block (file lock): call them off the cooperative pool.
public struct HistoryService: Sendable {
    public let projectDir: URL
    var store: ProjectStore { ProjectStore(directory: projectDir) }

    public init(projectDir: URL) { self.projectDir = projectDir }

    // MARK: - Reading

    /// All snapshots, oldest first (one per version: the newest file when a version has several).
    public func entries() throws(PipelineError) -> [HistoryEntry] {
        let store = self.store
        let files = try wrapStore { () throws(StoreError) in try store.historyFiles() }
        var activity: [Int: ProjectStore.Activity] = [:]
        for a in (try? store.activity()) ?? [] { activity[a.version] = a }
        return files.keys.sorted().compactMap { v in
            guard let file = files[v] else { return nil }
            let a = activity[v]
            return HistoryEntry(version: v, command: a?.command ?? Self.command(ofFile: file), summary: a?.summary ?? "",
                                time: a?.time, file: file)
        }
    }

    /// Newest first, at most `limit`.
    public func list(limit: Int = 20) throws(PipelineError) -> [HistoryEntry] {
        Array(try entries().reversed().prefix(max(limit, 0)))
    }

    public func state() throws(PipelineError) -> HistoryState {
        Self.state(of: try entries())
    }

    /// Undo/redo state as of project version `version`. Snapshots above it (a writer that died between writing
    /// its snapshot and replacing `project.json`) are not part of the history.
    public func state(upTo version: Int) throws(PipelineError) -> HistoryState {
        Self.state(of: try entries().filter { $0.version <= version })
    }

    /// The project content stored for `version`.
    public func project(atVersion version: Int) throws(PipelineError) -> Project {
        guard let entry = try entries().first(where: { $0.version == version }) else {
            throw .user("no history snapshot for v\(version)")
        }
        let url = store.historyDir.appendingPathComponent(entry.file)
        return try wrapStore { () throws(StoreError) in
            let data: Data
            do { data = try Data(contentsOf: url) } catch { throw .io(path: url.path, message: error.localizedDescription) }
            return try ProjectCoding.decode(data, path: url.path)
        }
    }

    /// FNV-1a digest of the `.history` file for `version` (nil if there is none).
    func snapshotDigest(version: Int) throws(PipelineError) -> String? {
        guard let entry = try entries().first(where: { $0.version == version }) else { return nil }
        let url = store.historyDir.appendingPathComponent(entry.file)
        return (try? Data(contentsOf: url)).map(ProjectSnapshot.digest(of:))
    }

    // MARK: - Writing

    /// Restores the state before the last change. Pass the caller's snapshot version/digest to refuse when the
    /// file changed since the caller looked (`.store(.conflict)` / `.store(.modifiedExternally)`).
    @discardableResult
    public func undo(expectedVersion: Int? = nil, expectedDigest: String? = nil) throws(PipelineError) -> ProjectSnapshot {
        try restore(expectedVersion: expectedVersion, expectedDigest: expectedDigest, command: "undo") { state throws(PipelineError) in
            guard let target = state.undoTarget else { throw .user("nothing to undo") }
            return target
        }
    }

    @discardableResult
    public func redo(expectedVersion: Int? = nil, expectedDigest: String? = nil) throws(PipelineError) -> ProjectSnapshot {
        try restore(expectedVersion: expectedVersion, expectedDigest: expectedDigest, command: "redo") { state throws(PipelineError) in
            guard let target = state.redoTarget else { throw .user("nothing to redo") }
            return target
        }
    }

    /// Writes the content of `version` as a new version (command `revert`; clears redo).
    @discardableResult
    public func revert(to version: Int, expectedVersion: Int? = nil, expectedDigest: String? = nil)
        throws(PipelineError) -> ProjectSnapshot
    {
        try restore(expectedVersion: expectedVersion, expectedDigest: expectedDigest, command: "revert") { state throws(PipelineError) in
            guard version >= 0, version <= state.head else { throw .user("no version \(version) (latest is v\(state.head))") }
            return version
        }
    }

    /// Brings a damaged `project.json` back as it was in `version`, or in the newest readable one.
    @discardableResult
    public func restoreDamaged(to version: Int? = nil) throws(PipelineError) -> Project {
        let store = self.store
        let project = try wrapStore { () throws(StoreError) in
            var version = version
            if version == nil { version = try store.lastReadableVersion() }
            guard let version else { throw .notFound(path: "a readable version in \(store.historyDir.path)") }
            return try store.restoreDamaged(to: version)
        }
        _ = try? ManualTextSync.reconcile(projectDir: projectDir)
        return project
    }

    private func restore(expectedVersion: Int?, expectedDigest: String?, command: String,
                         target pick: (HistoryState) throws(PipelineError) -> Int) throws(PipelineError) -> ProjectSnapshot {
        let store = self.store
        var current = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
        if let expectedVersion, current.version != expectedVersion {
            throw .store(.conflict(expected: expectedVersion, found: current.version))
        }
        if let expectedDigest, current.digest != expectedDigest {
            throw .store(.modifiedExternally(path: store.projectFile.path))
        }
        // A hand edit (no version bump) is not in `.history`: record it first so the restore can be undone.
        if try snapshotDigest(version: current.version) != current.digest {
            let snap = current
            current = try wrapStore { () throws(StoreError) in try store.recordHandEdit(snap) }
        }
        let all = try entries().filter { $0.version <= current.version }
        guard all.last?.version == current.version else {
            throw .user("history is missing v\(current.version); cannot \(command)")
        }
        let state = Self.state(of: all)
        let target = try pick(state)
        var content = try project(atVersion: target)
        // The folder moved with a later project rename, so the title stays with it.
        if all.contains(where: { $0.version > target && Self.kind(of: $0.command) == RenameProject.command }) {
            content.title = current.project.title
        }
        let summary = "\(command) v\(current.version): restored v\(target)"
        let saved = try wrapStore { () throws(StoreError) in
            try store.save(content, expectedVersion: current.version, expectedDigest: current.digest,
                           command: command, summary: summary)
        }
        // The restore is committed; bring words.json's manual text along (ADR 0018). A failure here is healed by
        // the next reconcile (app refresh or another history command), so it does not fail the undo.
        if saved.project.transcript?.corrections != current.project.transcript?.corrections {
            _ = try? ManualTextSync.reconcile(projectDir: projectDir)
        }
        return saved
    }

    // MARK: - Replay

    static func state(of entries: [HistoryEntry]) -> HistoryState {
        var undo: [Int] = [], redo: [Int] = []
        for e in entries {
            switch kind(of: e.command) {
            case "undo":
                if undo.count >= 2, let top = undo.popLast() { redo.append(top) }
            case "redo":
                if let r = redo.popLast() { undo.append(r) }
            case RenameProject.command:
                break  // the folder name, not an edit: nothing to undo
            default:
                undo.append(e.version)
                redo.removeAll()
            }
        }
        return HistoryState(head: entries.last?.version ?? 0, undoTarget: undo.count >= 2 ? undo[undo.count - 2] : nil,
                            redoTarget: redo.last)
    }

    /// "undo", "redo", or the sanitized command (a collision suffix `undo-2` still counts as undo).
    static func kind(of command: String) -> String {
        let c = ProjectStore.sanitize(command)
        for k in ["undo", "redo"] where c == k || (c.hasPrefix(k + "-") && Int(c.dropFirst(k.count + 1)) != nil) {
            return k
        }
        return c
    }

    /// `NNNN-command[-k].json` → NNNN.
    static func version(ofFile name: String) -> Int? {
        guard let dash = name.firstIndex(of: "-") else { return nil }
        return Int(name[..<dash])
    }

    /// `NNNN-command[-k].json` → `command[-k]` (used only when the activity log lacks the version).
    static func command(ofFile name: String) -> String {
        guard let dash = name.firstIndex(of: "-") else { return name }
        return String(name[name.index(after: dash)...].dropLast(".json".count))
    }
}

extension PipelineError {
    /// `project.json` has content that cannot be read, so a version from its history may help.
    public var isDamagedProject: Bool {
        guard case .store(.decode(let path, _)) = self else { return false }
        return path.hasSuffix("/project.json")
    }
}
