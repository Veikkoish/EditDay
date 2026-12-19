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
