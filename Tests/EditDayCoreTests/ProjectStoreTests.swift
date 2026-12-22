import Foundation
import Testing
@testable import EditDayCore

@Suite struct ProjectStoreTests {
    struct BodyError: Error {}

    private func makeStore(_ tmp: TempDir, lockTimeout: TimeInterval = 2) throws -> ProjectStore {
        let dir = tmp.url.appendingPathComponent("sim", isDirectory: true)
        var project = Project.new(id: "sim", title: "Sim")
        project.version = 9  // create resets to 0
        return try ProjectStore.create(at: dir, project: project, lockTimeout: lockTimeout)
    }

    @Test func createBuildsTreeAndLoads() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp)
        for sub in ["media", "derived", "derived/logs", ".history", "assets", "renders", "eval"] {
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(
                atPath: store.directory.appendingPathComponent(sub).path, isDirectory: &isDir)
            #expect(exists && isDir.boolValue, "missing \(sub)")
        }
        let project = try store.load()
        #expect(project.version == 0)
        #expect(project.id == "sim")
        #expect(FileManager.default.fileExists(atPath: store.historyDir.appendingPathComponent("0000-create.json").path))
        #expect(throws: StoreError.alreadyExists(path: store.projectFile.path)) {
            try ProjectStore.create(at: store.directory, project: project)
        }
        #expect(isUnlocked(store))
    }

    /// Finder and cloud copies can leave the hidden `.history` folder out.
    @Test func aProjectCopiedWithoutItsHistoryCanBeEdited() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp)
        try store.mutate(command: "one") { $0.title = "One"; return "one" }
        for name in [".history", "derived", "renders", "assets", "eval"] {
            try FileManager.default.removeItem(at: store.directory.appendingPathComponent(name))
        }
        #expect(try store.historyFiles().isEmpty)
        let edited = try store.mutate(command: "two") { $0.title = "Two"; return "two" }
        let files = try store.historyFiles()
        #expect(files[edited.version] != nil && files.count == 2, "the edit and what it started from")
    }

    @Test func loadMissingThrowsNotFound() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = ProjectStore(directory: tmp.url)
        #expect(throws: StoreError.notFound(path: store.projectFile.path)) { try store.load() }
    }

    @Test func mutateBumpsVersionWritesHistoryAndActivity() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp)
        let updated = try store.mutate(command: "Add Cut!") { project in
            project.cuts.append(Cut(id: "c1", source: "a", in: 0.5, out: 2))
            return "added c1"
        }
        #expect(updated.version == 1)
        #expect(try store.load() == updated)
        let snapshot = store.historyDir.appendingPathComponent("0001-add-cut.json")
        #expect(try Data(contentsOf: snapshot) == Data(contentsOf: store.projectFile))
        _ = try store.mutate(command: "trim") { project in
            project.cuts[0].out = 1.5
            return "trimmed c1"
        }
        let activity = try store.activity()
        #expect(activity.map(\.version) == [0, 1, 2])
        #expect(activity.map(\.command) == ["create", "Add Cut!", "trim"])
        #expect(activity.last?.summary == "trimmed c1")
        #expect(activity.allSatisfy { (try? Date($0.time, strategy: .iso8601)) != nil })
        #expect(isUnlocked(store))
    }

    @Test func mutateBodyErrorWritesNothing() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp)
        #expect {
            try store.mutate(command: "bad") { _ in throw BodyError() }
        } throws: { error in
            if case .mutationFailed(command: "bad", message: _) = error as? StoreError { return true }
            return false
        }
        #expect(try store.load().version == 0)
        #expect(try store.activity().count == 1)
        #expect(isUnlocked(store))
    }

    @Test func saveDetectsConflict() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp)
        var mine = try store.load()  // version 0
        _ = try store.mutate(command: "other") { _ in "external edit" }  // disk now 1
        mine.title = "Mine"
        #expect(throws: StoreError.conflict(expected: 0, found: 1)) {
            try store.save(mine, expectedVersion: mine.version)
        }
        let saved = try store.save(mine, expectedVersion: 1)
        #expect(saved.version == 2)
        #expect(try store.load().title == "Mine")
        #expect(FileManager.default.fileExists(atPath: store.historyDir.appendingPathComponent("0002-save.json").path))
    }

    /// Can the lock be taken right now (i.e. nobody holds it)?
    private func isUnlocked(_ store: ProjectStore) -> Bool {
        guard let lock = try? FileLock.acquire(at: store.lockFile, timeout: 0) else { return false }
        lock.release()
        return true
    }

    @Test func flockConflictsAcrossDescriptorsInOneProcess() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let path = tmp.url.appendingPathComponent("raw.lock").path
        let fd1 = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        let fd2 = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        defer { close(fd1); close(fd2) }
        #expect(flock(fd1, LOCK_EX | LOCK_NB) == 0)
        #expect(flock(fd2, LOCK_EX | LOCK_NB) == -1 && errno == EWOULDBLOCK)
        flock(fd1, LOCK_UN)
        #expect(flock(fd2, LOCK_EX | LOCK_NB) == 0)
    }

    @Test func liveContentionThrowsLocked() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp, lockTimeout: 0.2)
        let held = try store.acquireLock()
        #expect(throws: StoreError.locked(holderPID: getpid())) {
            try store.mutate(command: "x") { _ in "x" }
        }
        #expect(throws: StoreError.locked(holderPID: getpid())) {
            try FileLock.acquire(at: store.lockFile, timeout: 0.05)
        }
        held.release()
        #expect(try store.load().version == 0)
    }

    @Test func releaseThenAcquireWorks() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp, lockTimeout: 0.2)
        let first = try store.acquireLock()
        first.release()
        let second = try store.acquireLock()
        second.release()
        #expect(try store.mutate(command: "x") { _ in "x" }.version == 1)
        #expect(FileManager.default.fileExists(atPath: store.lockFile.path))  // persistent, never unlinked
        #expect(isUnlocked(store))
    }

    @Test func concurrentMutatesSerialize() async throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp, lockTimeout: 10)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask {
                    try store.mutate(command: "par") { project in
                        project.cuts.append(Cut(id: "c\(i)", source: "a", in: 0, out: 1))
                        return "added c\(i)"
                    }
                }
            }
            try await group.waitForAll()
        }
        let project = try store.load()
        #expect(project.version == 8)
        #expect(Set(project.cuts.map(\.id)).count == 8)
        let history = try FileManager.default.contentsOfDirectory(atPath: store.historyDir.path)
            .filter { $0.hasSuffix("-par.json") }
        #expect(Set(history).count == 8)
        let activity = try store.activity().filter { $0.command == "par" }
        #expect(activity.count == 8)
        #expect(Set(activity.map(\.version)) == Set(1...8))
    }

    @Test func historyNeverOverwrites() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp)
        let a = try store.writeHistorySnapshot(Data("a".utf8), version: 3, command: "x")
        let b = try store.writeHistorySnapshot(Data("b".utf8), version: 3, command: "x")
        let c = try store.writeHistorySnapshot(Data("c".utf8), version: 3, command: "x")
        #expect([a, b, c].map(\.lastPathComponent) == ["0003-x.json", "0003-x-2.json", "0003-x-3.json"])
        #expect(try Data(contentsOf: a) == Data("a".utf8))
    }

    @Test func activityFailureDoesNotFailCommit() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp)
        try FileManager.default.removeItem(at: store.activityFile)
        try FileManager.default.createDirectory(at: store.activityFile, withIntermediateDirectories: true)
        #expect(try store.mutate(command: "x") { _ in "x" }.version == 1)
        #expect(try store.load().version == 1)
    }

    @Test func staleTempFilesAreSwept() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let store = try makeStore(tmp)
        let old = store.directory.appendingPathComponent(".project.json.tmp-1-old")
        let fresh = store.directory.appendingPathComponent(".project.json.tmp-1-fresh")
        try Data().write(to: old)
        try Data().write(to: fresh)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: old.path)
        _ = try store.load()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test func historyFileNames() {
        #expect(ProjectStore.historyFileName(version: 7, command: "ingest") == "0007-ingest.json")
        #expect(ProjectStore.historyFileName(version: 12345, command: "a b") == "12345-a-b.json")
        #expect(ProjectStore.sanitize("Cut: Add / Trim") == "cut-add-trim")
        #expect(ProjectStore.sanitize("!!!") == "edit")
    }
}
