import Foundation
import Testing
@testable import EditDayCore

struct VideoAudioCompatibilityTests {
    @Test func oldClipRoundTripsWithoutOptingIntoAudio() throws {
        let old = Data(#"{"id":"v","start":{"t":0},"end":{"t":2},"placement":"full","kind":"video","lane":-1,"asset":"assets/v.mp4","future":42}"#.utf8)
        let clip = try JSONDecoder().decode(Cutaway.self, from: old)
        #expect(clip.includeAudio == nil)
        let encoded = try JSONEncoder().encode(clip)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["includeAudio"] == nil)
        #expect(json["future"] as? Int == 42)
        #expect(try JSONDecoder().decode(Cutaway.self, from: encoded) == clip)
        var enabled = clip
        enabled.includeAudio = true
        #expect(try JSONDecoder().decode(Cutaway.self, from: JSONEncoder().encode(enabled)) == enabled)
    }

    @Test func oldTrackSidecarRetainsLocksAndVisibility() throws {
        let old = Data(#"{"addedVideoTracks":2,"locked":[-1],"hidden":[0]}"#.utf8)
        let state = try JSONDecoder().decode(EditorTrackState.self, from: old)
        #expect(state.addedVideoTracks == 2)
        #expect(state.locked == [-1] && state.hidden == [0] && state.muted.isEmpty)
    }
}
