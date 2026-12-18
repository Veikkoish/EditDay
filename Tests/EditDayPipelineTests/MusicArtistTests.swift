import EditDayCore
import EditDayServices
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct MusicArtistTests {
    private static func track(_ id: String, _ artist: String) -> CatalogTrack {
        let json = #"{"id":"\#(id)","title":"T\#(id)","artist":"\#(artist)","genres":[],"duration":60,"url":"https://cdn.example.org/\#(id).mp3","license":"CC0","credit":"","source":"x","fileExtension":"mp3"}"#
        return try! JSONDecoder().decode(CatalogTrack.self, from: Data(json.utf8))
    }
    private static let tracks = [track("1", "Ada"), track("2", "bo"), track("3", "ada "), track("4", ""), track("5", "Bo"), track("6", "Cy"), track("7", "Ada")]

    @Test func listsArtistsByCountThenName() {
        let artists = MusicLibrary.artists(in: Self.tracks)
        #expect(artists.map(\.name) == ["Ada", "bo", "Cy"])
        #expect(artists.map(\.count) == [3, 2, 1])
        #expect(MusicLibrary.artists(in: []).isEmpty)
    }

    @Test func filtersByArtistIgnoringCaseAndSpaces() {
        #expect(MusicLibrary.filter(Self.tracks, artist: "ADA").map(\.id) == ["1", "3", "7"])
        #expect(MusicLibrary.filter(Self.tracks, artist: "Nobody").isEmpty)
        #expect(MusicLibrary.filter(Self.tracks, artist: nil).count == 7)
        #expect(MusicLibrary.filter(Self.tracks, artist: "  ").count == 7)
    }
}
