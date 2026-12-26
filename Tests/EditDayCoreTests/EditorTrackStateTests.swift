import Foundation
import Testing
@testable import EditDayCore

struct EditorTrackStateTests {
    @Test func settingsArePerProjectAndEmptyTracksCanBeRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var state = EditorTrackState()
        state.addedVideoTracks = 2
        state.locked = [-2]
        state.hidden = [0]
        try state.save(directory: root)
        #expect(EditorTrackState.load(directory: root) == state)
        #expect(EditorTrackState.load(directory: root.appendingPathComponent("other")) == EditorTrackState())
        let occupiedRemoval = state.removeLastEmptyTrack(occupied: [-2])
        #expect(!occupiedRemoval)
        let emptyRemoval = state.removeLastEmptyTrack(occupied: [-1])
        #expect(emptyRemoval)
        #expect(state.addedVideoTracks == 1 && state.locked.isEmpty)
    }

    /// A stopped cutout stays stopped at the next launch; files from before this say nothing about it.
    @Test func aStoppedCutoutIsRemembered() throws {
        #expect(try !JSONDecoder().decode(EditorTrackState.self, from: Data("{}".utf8)).cutoutPaused)
        var state = EditorTrackState()
        state.cutoutPaused = true
        #expect(try JSONDecoder().decode(EditorTrackState.self, from: JSONEncoder().encode(state)).cutoutPaused)
    }
}
