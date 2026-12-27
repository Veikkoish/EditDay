import Foundation
import Testing
@testable import EditDayCore

@Suite struct AudioSoloTests {
    private func mix() -> (ProjectAudio, UUID, UUID, UUID) {
        let ids = (UUID(), UUID(), UUID())
        var mix = ProjectAudio()
        mix.tracks = [ids.0, ids.1, ids.2].map { ProjectAudioTrack(id: $0, name: "t", asset: "a.m4a", referenceSource: nil, offset: 0) }
        mix.tracks[0].level.gainDB = -6
        mix.tracks[1].level.gainDB = -10
        mix.tracks[2].level.muted = true
        return (mix, ids.0, ids.1, ids.2)
    }

    @Test func soloMutesTheRestAndOpensWhatWasMuted() {
        let (mix, a, _, c) = mix()
        let alone = mix.hearing(only: .tracks([c]))
        #expect(alone.camera.muted && alone.tracks.map(\.level.muted) == [true, true, false])
        let camera = mix.hearing(only: .camera)
        #expect(!camera.camera.muted && camera.tracks.allSatisfy(\.level.muted))
        #expect(mix.hearing(only: .tracks([UUID()])) == mix)
        #expect(mix.hearing(only: .tracks([a])).tracks[0].level.gainDB == -6)
    }

    @Test func aRowMovesWithoutChangingItsBalance() {
        let (mix, a, b, c) = mix()
        #expect(mix.rowGainDB([a, b]) == -6)
        let moved = mix.movingRow([a, b], toGainDB: -1)
        #expect(moved.tracks.map(\.level.gainDB) == [-1, -5, 0])
        #expect(mix.movingRow([a, b], toGainDB: 20).tracks[0].level.gainDB == 0)
        #expect(mix.movingRow([c], toGainDB: .nan) == mix)
    }

    @Test func mixesFromBeforeLoudnessRoundTrip() throws {
        let old = Data(#"{"camera":{"gainDB":0,"muted":false},"tracks":[]}"#.utf8)
        var mix = try JSONDecoder().decode(ProjectAudio.self, from: old)
        #expect(mix.loudness == nil)
        #expect(try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(mix))["loudness"] == nil)
        mix.loudness = -16
        #expect(try JSONDecoder().decode(ProjectAudio.self, from: JSONEncoder().encode(mix)) == mix)
    }
}
