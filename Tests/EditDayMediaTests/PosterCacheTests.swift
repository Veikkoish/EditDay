import Foundation
import Testing
@testable import EditDayMedia

@Suite(.heavyMedia) struct PosterCacheTests {
    private func png() throws -> Data {
        try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
    }

    @Test func hitMutationAndCorruption() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.png")
        let folder = root.appendingPathComponent("cache")
        let cache = PosterCache(directory: folder)
        let bytes = try png()
        try bytes.write(to: source)
        #expect(await cache.image(source, maxSize: 32) != nil)
        let first = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: first.path)
        #expect(await cache.image(source, maxSize: 32) != nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: first.path)
        #expect((attributes[.modificationDate] as? Date) == old)
        try Data("broken".utf8).write(to: first)
        #expect(await cache.image(source, maxSize: 32) != nil)
        #expect(try Data(contentsOf: first) != Data("broken".utf8))
        try (bytes + Data([0])).write(to: source, options: .atomic)
        #expect(await cache.image(source, maxSize: 32) != nil)
        #expect(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).count == 2)
        #expect(await cache.image(source, maxSize: 64) != nil)
        #expect(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).count == 3)
        try FileManager.default.removeItem(at: source)
        #expect(await cache.image(source, maxSize: 32) == nil)
    }

    @Test func unavailableCacheStillGenerates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.png")
        try png().write(to: source)
        let cache = PosterCache(directory: source.appendingPathComponent("unavailable"))
        #expect(await cache.image(source) != nil)
        #expect(await cache.image(root.appendingPathComponent("missing.png")) == nil)
    }
    @Test func filmstripRequestsDistinctSourceTimesAndReusesFrames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = PosterCache(directory: root)
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        let first = try #require(await cache.image(source, maxSize: 64, videoTime: 0.1))
        let last = try #require(await cache.image(source, maxSize: 64, videoTime: 0.7))
        #expect(RenderTestSupport.meanAbsDiff(first, last) > 0.1)
        #expect(await cache.image(source, maxSize: 64, videoTime: 0.1) != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
        #expect(await cache.image(source, videoTime: -.infinity) == nil)
    }

}
