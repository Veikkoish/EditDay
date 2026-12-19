import Foundation
import Testing
@testable import EditDayMedia

@Suite struct ContentHashCacheTests {
    @Test func hitAndSameSizeChange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source")
        let cache = ContentHashCache(directory: root.appendingPathComponent("cache"))
        try Data("abc".utf8).write(to: file)
        let first = try cache.sha256(file)
        let hit = try cache.sha256(file) { (_: URL) throws(MediaError) -> String in
            throw .io(path: file.path, message: "Unexpected cache miss")
        }
        #expect(first == hit)
        // Replacing the inode invalidates even when size and modification time match.
        let date = try #require(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        try Data("xyz".utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let changed = try cache.sha256(file)
        #expect(changed != first)
        #expect(changed == (try ContentHasher.sha256(file)))
    }

    @Test func mutationDuringHashIsRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source")
        try Data("abc".utf8).write(to: file)
        let cache = ContentHashCache(directory: root.appendingPathComponent("cache"))
        do {
            _ = try cache.sha256(file) { (url: URL) throws(MediaError) -> String in
                let hash = try ContentHasher.sha256(url)
                do { try Data("changed".utf8).write(to: url) }
                catch { throw .io(path: url.path, message: error.localizedDescription) }
                return hash
            }
            Issue.record("Expected mutation failure")
        } catch {
            guard case .io = error else { Issue.record("Unexpected error"); return }
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("cache").path))
    }

    @Test func unavailableCacheStillHashes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source")
        try Data("abc".utf8).write(to: file)
        let cache = ContentHashCache(directory: file.appendingPathComponent("invalid"))
        #expect(try cache.sha256(file) == ContentHasher.sha256(file))
    }
}
