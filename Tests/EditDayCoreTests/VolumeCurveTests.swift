import Foundation
import Testing
@testable import EditDayCore

@Suite struct VolumeCurveTests {
    private func keys(_ list: [(Double, Double)]) -> [VolumeKeyframe] { list.map { VolumeKeyframe(time: $0.0, gainDB: $0.1) } }
    private func close(_ a: Double, _ b: Double, _ slack: Double = 1e-9) -> Bool { abs(a - b) < slack }

    @Test func holdsItsEndsAndChangesEvenlyBetween() {
        let curve = VolumeCurve(keys([(4, 0), (2, -20)]))
        #expect(curve.keys.map(\.time) == [2, 4])
        #expect(close(curve.amplitude(at: -5), 0.1) && close(curve.amplitude(at: 2), 0.1))
        #expect(close(curve.amplitude(at: 3), 0.55) && curve.amplitude(at: 4) == 1 && curve.amplitude(at: 90) == 1)
        #expect(VolumeCurve(nil).amplitude(at: 1) == 1 && VolumeCurve([]).stored == nil)
    }

    @Test func badPointsNeverReachTheSound() {
        let curve = VolumeCurve(keys([(1, .nan), (.infinity, -3), (1, 12), (2, -400), (2.005, -6), (3, 0)]))
        #expect(curve.keys.map(\.gainDB) == [0, -6, 0])
        #expect(!VolumeCurve.isValid(keys([(1, 3)])) && !VolumeCurve.isValid(keys([(.nan, 0)])) && VolumeCurve.isValid(keys([(1, -60)])) && VolumeCurve.isValid(nil))
    }

    @Test func pointsAreAddedMovedAndTakenAway() {
        let curve = VolumeCurve(keys([(1, 0), (2, -10), (3, 0)]))
        #expect(curve.setting(-5, at: 1.5).keys.map(\.time) == [1, 1.5, 2, 3])
        #expect(curve.setting(-5, at: 2.01).keys.map(\.time) == [1, 2.01, 3], "one that is as good as there is replaced")
        #expect(curve.removing(near: 2.04, reach: 0.05)?.keys.count == 2 && curve.removing(near: 2.5, reach: 0.05) == nil)
        let far = curve.moving(1, to: 9, gainDB: -80, limits: 0...5)
        #expect(close(far.keys[1].time, 3 - VolumeCurve.spacing) && far.keys[1].gainDB == -60)
        #expect(curve.moving(2, to: 9, gainDB: 4, limits: 0...5).keys[2] == VolumeKeyframe(time: 5, gainDB: 0))
        #expect(curve.moving(7, to: 1, gainDB: 0, limits: 0...5) == curve)
    }

    @Test func aPieceOfTheRecordingSoundsTheSame() {
        let curve = VolumeCurve(keys([(1, 0), (3, -20), (6, -6)]))
        let piece = curve.cut(to: 2...5), turned = curve.cut(to: 2...5, backwards: true)
        for t in stride(from: 0.0, through: 3, by: 0.1) {
            #expect(close(piece.amplitude(at: t), curve.amplitude(at: 2 + t), 1e-6))
            #expect(close(turned.amplitude(at: t), curve.amplitude(at: 5 - t), 1e-6))
        }
        #expect(VolumeCurve(keys([(1, -9)])).cut(to: 2...5).keys.count == 1)
    }

    @Test func silencePartsAreKnown() {
        let curve = VolumeCurve(keys([(1, -60), (2, -60), (3, 0), (4, -60)]))
        #expect(curve.audible(in: 0...9) == [2...4])
        #expect(VolumeCurve(keys([(1, -20)])).audible(in: 0...9) == [0...9])
        #expect(VolumeCurve(keys([(1, -60)])).audible(in: 0...9).isEmpty)
    }

    @Test func oldProjectsStayAsTheyAreAndUnknownFieldsAreKept() throws {
        let id = UUID()
        let old = #"{"id":"\#(id.uuidString)","name":"m","asset":"a.wav","offset":1,"level":{"gainDB":-6,"muted":false}}"#
        let track = try JSONDecoder().decode(ProjectAudioTrack.self, from: Data(old.utf8))
        #expect(track.duck == nil && track.volumeKeyframes == nil && track.voice == nil)
        let saved = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(track))
        #expect(saved == (try JSONDecoder().decode(JSONValue.self, from: Data(old.utf8))))

        let level = #""level":{"gainDB":-6,"muted":false}"#, keys = #""volumeKeyframes":[{"time":1.5,"gainDB":-12,"ease":"in"}]"#
        let new = #"{"id":"\#(id.uuidString)","name":"m","asset":"a.wav","offset":1,\#(level),"voice":false,"duck":{"by":9,"shape":"soft"},\#(keys)}"#
        let newer = try JSONDecoder().decode(ProjectAudioTrack.self, from: Data(new.utf8))
        #expect(newer.duck?.by == 9 && newer.volumeKeyframes?.first?.time == 1.5)
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(newer)) == JSONDecoder().decode(JSONValue.self, from: Data(new.utf8)))
        #expect(newer.copy(id: id) == newer)
        #expect(try JSONDecoder().decode(AudioDuck.self, from: Data("{}".utf8)).by == AudioDuck.standard)
    }

    /// A slip in a hand edit is refused with its place, like every other time.
    @Test func impossibleTimesAreFound() throws {
        let json = #"{"audioMix":{"camera":{},"tracks":[{"volumeKeyframes":[{"time":1e300,"gainDB":0}]}]}}"#
        #expect(ProjectLimits.problem(in: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))?.contains("volumeKeyframes[0].time") == true)
    }

    // MARK: - Edits keep it with the sound

    private func music() -> ProjectAudioTrack {
        var track = ProjectAudioTrack(id: UUID(), name: "Song", asset: "song.wav", referenceSource: nil, offset: 2)
        track.sourceDuration = 20
        track.volumeKeyframes = keys([(1, -30), (6, 0), (12, -12)])
        track.duck = AudioDuck(by: 15)
        return track
    }

    /// What is heard at an output time, whichever of `tracks` plays there.
    private func gain(_ tracks: [ProjectAudioTrack], at time: Double) -> Double? {
        tracks.first { $0.offset + ($0.trimIn ?? 0) <= time && time < $0.outputEnd ?? 0 }.map { VolumeCurve($0.volumeKeyframes).amplitude(at: time - $0.offset) }
    }

    @Test func splitTrimAndMoveKeepTheCurveOnTheSound() throws {
        let track = music(), grid = FrameGrid(fps: 30)
        let (left, right) = try AudioTrackEditing.split(track, frame: 300, duration: 20, grid: grid)
        for t in stride(from: 2.0, to: 22, by: 0.5) { #expect(gain([left, right], at: t) == gain([track], at: t)) }
        #expect(right.duck == track.duck)
        let trimmed = try AudioTrackEditing.trim(track, edge: .start, frame: 240, duration: 20, grid: grid)
        for t in stride(from: 8.0, to: 22, by: 0.5) { #expect(gain([trimmed], at: t) == gain([track], at: t)) }
        #expect(try AudioTrackEditing.trim(trimmed, edge: .start, frame: 60, duration: 20, grid: grid) == track, "trimming back brings all of it back")
        var moved = track
        moved.offset += 3
        #expect(gain([moved], at: 9) == gain([track], at: 6))
    }

    @Test func cutsInExtractedSoundJoinAgainWithBothCurves() {
        let one = keys([(1, 0), (4, -20)]), two = keys([(6, -6), (8, 0)])
        #expect(VolumeCurve.joined([(one, 0...3), (one, 3...9)]) == one)
        let joined = VolumeCurve(VolumeCurve.joined([(one, 0...5), (two, 5...9)]))
        for t in stride(from: 0.0, through: 9, by: 0.25) where abs(t - 5) > 0.02 {
            #expect(close(joined.amplitude(at: t), VolumeCurve(t < 5 ? one : two).amplitude(at: t), 1e-6))
        }
        #expect(VolumeCurve.joined([(nil, 0...1), (nil, 1...2)]) == nil)
    }
}
