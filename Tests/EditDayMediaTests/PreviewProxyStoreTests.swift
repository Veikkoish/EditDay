import EditDayCore
import EditDayMedia
import Foundation
import Testing

@Suite struct PreviewProxyStoreTests {
    @Test func generatedProxyIsReusableAndInvalidatedBySourceChanges() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "rotated", withExtension: "mp4", subdirectory: "Fixtures"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("source.mp4")
        try FileManager.default.copyItem(at: fixture, to: original)
        let bytes = try Data(contentsOf: original)
        let source = Source(id: "a", mediaId: "fixture", path: "source.mp4", duration: 1)
        let store = PreviewProxyStore(directory: root.appendingPathComponent("proxies"))
        #expect(store.existing(source, original: original) == nil)
        let proxy = try await store.generate(source, original: original)
        #expect(store.existing(source, original: original) == proxy)
        #expect(try await store.generate(source, original: original) == proxy)
        #expect(try Data(contentsOf: original) == bytes)
        try Data([0]).write(to: proxy)
        #expect(store.existing(source, original: original) == nil)
        async let first = store.generate(source, original: original)
        async let second = store.generate(source, original: original)
        let (a, b) = try await (first, second)
        let published = try #require(store.existing(source, original: original))
        #expect(published == a || published == b)
        #expect(FileManager.default.fileExists(atPath: a.path) && FileManager.default.fileExists(atPath: b.path))
        try (bytes + Data([0])).write(to: original)
        #expect(store.existing(source, original: original) == nil)
    }

    @Test func unsafeSourceIDDoesNotCreateFiles() async throws {
        let source = Source(id: "../outside", mediaId: "fixture", path: "source.mp4", duration: 1)
        let store = PreviewProxyStore(directory: FileManager.default.temporaryDirectory)
        #expect(store.existing(source, original: URL(fileURLWithPath: "/missing")) == nil)
        await #expect(throws: PreviewProxyError.self) {
            try await store.generate(source, original: URL(fileURLWithPath: "/missing"))
        }
    }
}
