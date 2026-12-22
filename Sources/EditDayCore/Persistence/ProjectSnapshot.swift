import Foundation

/// A loaded `project.json` plus the identity of the exact bytes it came from.
///
/// `digest` is the FNV-1a 64 hash of the file bytes (16 lowercase hex digits). Two snapshots with the same
/// version but different digests mean the file was edited without a version bump (e.g. by hand).
public struct ProjectSnapshot: Sendable, Equatable {
    public var project: Project
    public var digest: String
    public var modified: Date

    public init(project: Project, digest: String, modified: Date) {
        self.project = project; self.digest = digest; self.modified = modified
    }

    public var version: Int { project.version }

    /// FNV-1a 64 of `data`, as 16 lowercase hex digits.
    public static func digest(of data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }
}

extension ProjectStore {
    /// Reads `project.json` once and returns the decoded project with the digest of those same bytes.
    public func loadSnapshot() throws(StoreError) -> ProjectSnapshot {
        sweepTempFiles()
        let data = try FileIO.read(projectFile)
        let project = try ProjectCoding.decode(data, path: projectFile.path)
        let modified = (try? FileManager.default.attributesOfItem(atPath: projectFile.path))?[.modificationDate] as? Date
        return ProjectSnapshot(project: project, digest: ProjectSnapshot.digest(of: data), modified: modified ?? Date())
    }

    /// Writes `project` only if the file on disk is exactly the one the caller loaded: same `version` (else
    /// `.conflict`) and same bytes (else `.modifiedExternally`, e.g. a hand edit that kept the version).
    /// The saved project gets `version = expectedVersion + 1`, or `+ 2` when the caller's base was a hand edit that had to
    /// be committed first (see `recordExternalEdit`); returns the snapshot of the bytes written.
    @discardableResult
    public func save(
        _ project: Project, expectedVersion: Int, expectedDigest: String, command: String = "save",
        summary: String = "saved"
    ) throws(StoreError) -> ProjectSnapshot {
        let lock = try acquireLock()
        defer { lock.release() }
        return try saveLocked(project, expectedVersion: expectedVersion, expectedDigest: expectedDigest,
                              command: command, summary: summary)
    }

    /// `save(_:expectedVersion:expectedDigest:)` for a caller that already holds the project lock (`held`), e.g. to
    /// write derived files and `project.json` in one lock hold after checking its base. Same checks and result.
    @discardableResult
    public func save(
        _ project: Project, expectedVersion: Int, expectedDigest: String, command: String = "save",
        summary: String = "saved", holding held: HeldLock
    ) throws(StoreError) -> ProjectSnapshot {
        guard held.lock.url.standardizedFileURL == lockFile.standardizedFileURL, held.lock.isHeld else {
            throw .lockNotHeld(path: lockFile.path)
        }
        return try saveLocked(project, expectedVersion: expectedVersion, expectedDigest: expectedDigest,
                              command: command, summary: summary)
    }

    /// Commits a hand edit of `project.json` as its own version when there is one, so a later write or undo can't drop it.
    /// `seen` must still be what is on disk.
    public func recordHandEdit(_ seen: ProjectSnapshot) throws(StoreError) -> ProjectSnapshot {
        let lock = try acquireLock()
        defer { lock.release() }
        let onDisk = try loadSnapshot()
        guard onDisk.version == seen.version else { throw .conflict(expected: seen.version, found: onDisk.version) }
        guard onDisk.digest == seen.digest else { throw .modifiedExternally(path: projectFile.path) }
        _ = try recordExternalEdit(onDisk.project, bytes: try FileIO.read(projectFile))
        return try loadSnapshot()
    }

    private func saveLocked(
        _ project: Project, expectedVersion: Int, expectedDigest: String, command: String, summary: String
    ) throws(StoreError) -> ProjectSnapshot {
        let onDisk = try loadSnapshot()
        guard onDisk.version == expectedVersion else {
            throw .conflict(expected: expectedVersion, found: onDisk.version)
        }
        guard onDisk.digest == expectedDigest else { throw .modifiedExternally(path: projectFile.path) }
        var saved = project
        saved.version = try recordExternalEdit(onDisk.project, bytes: try FileIO.read(projectFile)) + 1
        let data = try commit(saved, command: command, summary: summary)
        let modified = (try? FileManager.default.attributesOfItem(atPath: projectFile.path))?[.modificationDate] as? Date
        return ProjectSnapshot(project: saved, digest: ProjectSnapshot.digest(of: data), modified: modified ?? Date())
    }
}
