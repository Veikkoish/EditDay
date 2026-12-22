import Foundation
import Testing
@testable import EditDayCore

@Suite struct ClipFadesTests {
    @Test func aSplitClipDoesNotFadeAtTheCut() throws {
        let halves = ClipFades(fadeIn: 0.5, fadeOut: 1).halves
        #expect(halves.left == ClipFades(fadeIn: 0.5) && halves.right == ClipFades(fadeOut: 1))
        #expect(ClipFades(fadeIn: 0.5).halves.right == nil)
        var track = ProjectAudioTrack(id: UUID(), name: "music", asset: "m.wav", referenceSource: nil, offset: 0)
        track.fades = ClipFades(fadeIn: 0.5, fadeOut: 1)
        let (left, right) = try AudioTrackEditing.split(track, frame: 60, duration: 8, grid: FrameGrid(fps: 30))
        #expect(left.fades == halves.left && right.fades == halves.right)
    }

    @Test func normalizesAndEvaluatesLinearEnvelope() {
        let fades = ClipFades(fadeIn: 4, fadeOut: 2)
        let normalized = fades.normalized(duration: 3)
        #expect(normalized == ClipFades(fadeIn: 2, fadeOut: 1))
        #expect(fades.gain(at: 0, duration: 3) == 0)
        #expect(fades.gain(at: 1, duration: 3) == 0.5)
        #expect(fades.gain(at: 2, duration: 3) == 1)
        #expect(fades.gain(at: 2.5, duration: 3) == 0.5)
        #expect(fades.gain(at: 3, duration: 3) == 0)
        #expect(ClipFades().gain(at: 0, duration: 3) == 1)
        #expect(!ClipFades(fadeIn: .nan).isValid)
        #expect(!ClipFades(fadeOut: 11).isValid)
        #expect(ClipFades(fadeIn: -1).gain(at: 1, duration: 3) == 1)
    }

    @Test func legacyAudioTrackRoundTrips() throws {
        let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","name":"Mic","asset":"assets/m.wav","offset":0,"level":{"gainDB":0,"muted":false}}"#.utf8)
        let track = try JSONDecoder().decode(ProjectAudioTrack.self, from: data)
        #expect(track.fades == nil)
        let encoded = try JSONEncoder().encode(track)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["fades"] == nil)
        var edited = track
        edited.fades = ClipFades(fadeIn: 0.5, fadeOut: 1)
        #expect(try JSONDecoder().decode(ProjectAudioTrack.self, from: JSONEncoder().encode(edited)) == edited)
    }
    @Test func nestedFadeAndTransformUnknownFieldsSurvive() throws {
        let fades = try JSONDecoder().decode(ClipFades.self, from: Data(#"{"fadeIn":0.3,"fadeOut":0.5,"future":"curve"}"#.utf8))
        #expect(fades.extras["future"] == .string("curve"))
        #expect(try JSONDecoder().decode(ClipFades.self, from: JSONEncoder().encode(fades)) == fades)
        let transform = try JSONDecoder().decode(OverlayTransform.self, from: Data(#"{"x":0,"y":0,"scale":1,"opacity":1,"future":true}"#.utf8))
        #expect(transform.extras["future"] == .bool(true))
        #expect(try JSONDecoder().decode(OverlayTransform.self, from: JSONEncoder().encode(transform)) == transform)
    }

}

@Suite struct AudioTrimModelTests {
    @Test func trimFieldsAreOptionalAndRoundTrip() throws {
        let legacy = Data(#"{"id":"00000000-0000-0000-0000-000000000001","name":"M","asset":"assets/audio/m.wav","offset":2,"level":{"gainDB":0,"muted":false}}"#.utf8)
        var track = try JSONDecoder().decode(ProjectAudioTrack.self, from: legacy)
        #expect(track.trimIn == nil && track.trimOut == nil && track.isTrimValid)
        #expect(!String(decoding: try JSONEncoder().encode(track), as: UTF8.self).contains("trim"))
        track.trimIn = 1; track.trimOut = 5
        #expect(try JSONDecoder().decode(ProjectAudioTrack.self, from: JSONEncoder().encode(track)) == track)
        track.trimOut = 0.5
        #expect(!track.isTrimValid)
    }
}
