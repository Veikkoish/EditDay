import Foundation
import Testing
@testable import EditDayCore

struct AudioLanesTests {
    let map = TimelineMap(cuts: [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "b", in: 0, out: 2)])

    func track(_ asset: String, _ source: String?, offset: Double = 0) -> ProjectAudioTrack {
        var t = ProjectAudioTrack(id: UUID(), name: asset, asset: asset, referenceSource: source, offset: offset)
        t.sourceDuration = 2
        return t
    }

    @Test func oneRecordingSharesARowAndOthersGetTheirOwn() {
        let mic1 = track("mic", "a"), mic2 = track("mic", "b"), music = track("music", nil)
        #expect(AudioLanes.rows([mic1, mic2, music], map: map) == [[mic1.id, mic2.id], [music.id]])
        #expect(AudioLanes.rows([mic1, track("mic", "a")], map: map).count == 2)  // overlapping copies stay visible
        #expect(AudioLanes.rows([], map: map).isEmpty)
    }

    @Test func movingBetweenRows() {
        let mic = track("mic", "a"), late = track("fix", nil, offset: 2), music = track("music", nil)
        let joined = AudioLanes.place(late, row: 0, in: [mic, late, music], map: map)
        #expect(AudioLanes.rows(joined, map: map) == [[mic.id, late.id], [music.id]])
        // Music plays over the mic, so it cannot hide behind it.
        let blocked = AudioLanes.place(music, row: 0, in: joined, map: map)
        #expect(AudioLanes.rows(blocked, map: map) == [[mic.id, late.id], [music.id]])
        let apart = AudioLanes.place(joined[1], row: 2, in: joined, map: map)
        #expect(AudioLanes.rows(apart, map: map) == [[mic.id], [music.id], [late.id]])
        #expect(apart.map(\.id) == joined.map(\.id))
    }

    @Test func laneRoundTripsAndOldProjectsHaveNone() throws {
        var t = track("mic", nil)
        let old = try JSONEncoder().encode(t)
        #expect(!String(decoding: old, as: UTF8.self).contains("lane"))
        #expect(try JSONDecoder().decode(ProjectAudioTrack.self, from: old).lane == nil)
        t.lane = 3
        #expect(try JSONDecoder().decode(ProjectAudioTrack.self, from: JSONEncoder().encode(t)).lane == 3)
    }

    @Test func deletingAVideoTrackMovesTheOnesAboveDown() {
        var state = EditorTrackState()
        state.addedVideoTracks = 3
        state.hidden = [1, -3]; state.muted = [-2]; state.locked = [-1]
        state.removeTrack(-2)
        #expect(state.addedVideoTracks == 2 && state.hidden == [1, -2] && state.muted.isEmpty && state.locked == [-1])
        state.removeTrack(1)
        #expect(state.closedGraphics == [1] && state.hidden == [-2] && state.addedVideoTracks == 2)
    }

    @Test func aMarqueeCannotStartOnLinkedSound() {
        let row = Marquee.Row(targets: [], blocked: [1...2])
        #expect(Marquee.startsOnTarget(rows: [row], row: 0, time: 1.5) && !Marquee.startsOnTarget(rows: [row], row: 0, time: 3))
        #expect(Marquee.targets(rows: [row], range: 0..<1, time: 0...9).isEmpty)
    }
}
