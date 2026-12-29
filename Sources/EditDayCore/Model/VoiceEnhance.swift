import Foundation

/// Clearer, more even speech, for every voice of the project at once (`ProjectAudio.voiceEnhance`). Music and the sound of overlays
/// stay as they are.
public enum VoiceEnhance {
    /// What switching it on starts with.
    public static let standard = 0.5
    public static let range = 0.0...1.0

    /// As it is stored: whole percent, and nothing for off.
    public static func stored(_ amount: Double?) -> Double? {
        guard let amount, amount.isFinite else { return nil }
        let rounded = (min(1, max(0, amount)) * 100).rounded() / 100
        return rounded > 0 ? rounded : nil
    }

    public static func text(_ amount: Double) -> String { "\(Int((amount * 100).rounded())) %" }
}

extension ProjectAudio {
    /// The amount that is in effect; nil = the voice as recorded.
    public var enhancement: Double? { VoiceEnhance.stored(voiceEnhance) }

    /// The tracks it is for: linked microphones, sound taken out of clips and voice-overs, where they can be heard.
    public var enhancedTracks: [ProjectAudioTrack] { enhancement == nil ? [] : tracks.filter { $0.isVoice && $0.isHeard } }

    public var enhancesCamera: Bool { enhancement != nil && !camera.muted && camera.gainDB > VolumeCurve.bottom }
}
