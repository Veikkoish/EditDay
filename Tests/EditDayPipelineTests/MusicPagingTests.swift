import EditDayPipeline
import EditDayServices
import Foundation
import Testing

@Suite struct MusicPagingTests {
    private func track(_ id: String, _ title: String) throws -> CatalogTrack {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": id, "title": title, "artist": "", "genres": [], "duration": 0,
            "url": "https://example.org/unused.mp3", "license": "CC0", "credit": "",
            "source": "test", "fileExtension": "mp3"
        ])
        return try JSONDecoder().decode(CatalogTrack.self, from: data)
    }

    @Test func mergeKeepsFirstOccurrenceAndOrder() throws {
        let a = try track("a", "Original")
        let b = try track("b", "Second")
        let c = try track("c", "Third")
        let merged = MusicLibrary.merging([a, b], with: [try track("a", "Duplicate"), c, c])
        #expect(merged == [a, b, c])
    }
}

@Suite struct LocalMusicFolderTests {
    private func makeFolder(_ names: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("music-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for name in names { try Data([0]).write(to: dir.appendingPathComponent(name)) }
        return dir
    }

    @Test func searchesOnlyAudioFilesInChosenFolder() throws {
        let dir = try makeFolder(["Lofi Rain.mp3", "sub/Lofi Night.wav", "notes.txt", "Epic.m4a"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = MusicLibrary().search("lofi", folder: dir.path)
        #expect(page.tracks.map(\.title) == ["Lofi Rain", "Lofi Night"])
        #expect(MusicLibrary().search("", folder: dir.path).tracks.count == 3)
    }

    @Test func missingFolderReportsNote() {
        let page = MusicLibrary().search("", folder: "/nonexistent/\(UUID().uuidString)")
        #expect(page.tracks.isEmpty && page.notes.count == 1)
    }

    @Test func pagesUseTheOriginalScanAfterFolderChanges() throws {
        let names = (0..<25).map { "Track \($0).wav" }
        let dir = try makeFolder(names)
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = MusicLibrary().scan("", folder: dir.path)
        try FileManager.default.removeItem(at: dir.appendingPathComponent(names[24]))
        let first = MusicLibrary.page(snapshot, number: 1)
        let second = MusicLibrary.page(snapshot, number: 2)
        #expect(first.tracks.count == 20 && first.nextPage == 2)
        #expect(second.tracks.count == 5 && second.nextPage == nil)
        #expect(MusicLibrary().scan("", folder: dir.path).tracks.count == 24)
    }

    @Test func blankFolderFallsBackToDefaultAndTildeExpands() {
        #expect(MusicLibrary.folder("  ").path == MusicLibrary.defaultFolder)
        #expect(MusicLibrary.folder("~/Music").path == NSHomeDirectory() + "/Music")
    }
}
