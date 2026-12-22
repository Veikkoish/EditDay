import EditDayCore
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// Writes that race with opening a project, and writes that need the project lock.
@Suite(.serialized) struct SessionSafetyTests {
    let f: SessionFixture

    init() throws { f = try SessionFixture() }

    @Test func aChangeRightAfterStartIsSeen() async throws {
        for round in 0..<20 {
            let url = f.dir.appendingPathComponent("watched-\(round)")
            try Data("a".utf8).write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            let seen = Mutex(false)
            let watcher = FileWatcher(url: url) { seen.withLock { $0 = true } }
            watcher.start()
            try handle.write(contentsOf: Data("b".utf8))
            let deadline = ContinuousClock.now + .seconds(2)
            while !seen.withLock({ $0 }), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            watcher.cancel()
            try handle.close()
            #expect(seen.withLock { $0 }, "round \(round): the change was missed")
        }
    }

    @Test func captionsWaitForTheProjectLock() async throws {
        let held = try f.store.acquireExclusive()
        #expect(throws: PipelineError.self) { try GenerateCaptions().run(projectDir: f.dir) }
        #expect(!FileManager.default.fileExists(atPath: f.dir.appendingPathComponent(TranscriptFiles.captionsFile).path))
        held.release()
        #expect(try GenerateCaptions().run(projectDir: f.dir).cards > 0)
    }

    @Test func savingWithoutTheLockIsRefused() throws {
        let base = try f.store.loadSnapshot()
        func save(_ held: ProjectStore.HeldLock) throws {
            _ = try f.store.save(base.project, expectedVersion: base.version, expectedDigest: base.digest, holding: held)
        }
        // Released, and then taken again by someone else.
        let old = try f.store.acquireExclusive()
        old.release()
        #expect(throws: StoreError.lockNotHeld(path: f.store.lockFile.path)) { try save(old) }
        let current = try f.store.acquireExclusive()
        #expect(throws: StoreError.lockNotHeld(path: f.store.lockFile.path)) { try save(old) }
        // Another project's lock.
        let other = try SessionFixture()
        let foreign = try other.store.acquireExclusive()
        #expect(throws: StoreError.lockNotHeld(path: f.store.lockFile.path)) { try save(foreign) }
        foreign.release()
        #expect(try f.store.loadSnapshot().digest == base.digest)
        try save(current)
        current.release()
        #expect(try f.store.load().version == base.version + 1)
    }

    @Test func speedOnARecordingWithoutCutsIsOneUndoStep() async throws {
        let session = try await ProjectSession.open(f.dir, watch: false)
        let id = try #require(await session.content.map.entries.first?.cutID)
        let before = await session.content.duration
        let saved = try await session.setCutSpeed(ids: [id], speed: 2, expected: EditBase(await session.snapshot))
        #expect(saved.project.cuts.map(\.effectiveSpeed) == [2])
        #expect(abs(await session.content.duration - before / 2) < 1e-6)
        #expect(try await session.undo().project.cuts.isEmpty)
    }
}
