import Foundation
import Testing
@testable import EditDayCore

@Suite struct VoiceEnhanceTests {
    /// A mix of before this feature reads and writes as it was, and an amount survives the way there and back.
    @Test func oldMixesAreUntouched() throws {
        let old = #"{"camera":{"gainDB":-3,"muted":false},"tracks":[]}"#
        var mix = try JSONDecoder().decode(ProjectAudio.self, from: Data(old.utf8))
        #expect(mix.voiceEnhance == nil && mix.enhancement == nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(mix), as: UTF8.self) == old)
        mix.voiceEnhance = 0.35
        #expect(try JSONDecoder().decode(ProjectAudio.self, from: encoder.encode(mix)) == mix)
        #expect(mix.forPlatform("youtube").enhancement == 0.35)
    }

    @Test func onlyVoicesThatAreHeard() {
        var mix = ProjectAudio()
        func track(_ name: String, reference: String? = nil, _ change: (inout ProjectAudioTrack) -> Void = { _ in }) -> ProjectAudioTrack {
            var t = ProjectAudioTrack(id: UUID(), name: name, asset: "\(name).wav", referenceSource: reference, offset: 0)
            change(&t)
            return t
        }
        mix.tracks = [track("song"), track("mic", reference: "a"), track("Voice-over"), track("narration") { $0.voice = true },
                      track("room", reference: "a") { $0.voice = false }, track("off", reference: "a") { $0.level.muted = true }]
        #expect(mix.enhancedTracks.isEmpty && !mix.enhancesCamera)
        mix.voiceEnhance = 0.5
        #expect(mix.enhancedTracks.map(\.name) == ["mic", "Voice-over", "narration"] && mix.enhancesCamera)
        mix.camera.muted = true
        #expect(!mix.enhancesCamera)
        #expect(VoiceEnhance.stored(0.001) == nil && VoiceEnhance.stored(.nan) == nil && VoiceEnhance.stored(3) == 1 && VoiceEnhance.stored(0.504) == 0.5)
    }
}
