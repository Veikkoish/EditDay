import EditDayCore
import Foundation

/// How loud one row of the mix is at a moment, worked out from the waveforms: the bars in the Mixer.
public enum SoundMeter {
    public struct Sound: Sendable {
        public var spans: [WaveformSpan]
        public var peaks: [UInt8]
        public var level: TrackLevel
        /// Fades, volume points and ducking.
        public var envelope: TrackEnvelope?
        public init(spans: [WaveformSpan], peaks: [UInt8], level: TrackLevel, envelope: TrackEnvelope? = nil) {
            self.spans = spans; self.peaks = peaks; self.level = level; self.envelope = envelope
        }
    }

    static let floorDB = -48.0

    /// 0 (silent) to 1 (full scale) at timeline time `time`, evenly spread over decibels. The loudest sound counts.
    public static func reading(_ sounds: [Sound], at time: Double) -> Double {
        let loudest = sounds.map { sound -> Double in
            guard let span = sound.spans.first(where: { $0.range.contains(time) }),
                  let peak = span.peak(sound.peaks, from: time, to: time + 0.05) else { return 0 }
            return Double(peak) / 255 * Double(sound.level.volume) * (sound.envelope?.gain(at: span.recording(at: time), output: time) ?? 1)
        }.max() ?? 0
        guard loudest > 0 else { return 0 }
        return min(1, max(0, 1 - 20 * log10(loudest) / floorDB))
    }
}

extension SessionContent {
    /// The content with everything but `solo` silent, for listening.
    func hearing(only solo: AudioSolo?) -> SessionContent {
        guard let solo else { return self }
        let mix = inputs.project.audioMix ?? ProjectAudio()
        // The soloed clips are gone. (Not "the mix stays the same": it can be what solo asks for already, with overlays still heard.)
        if case .tracks(let ids) = solo, !mix.tracks.contains(where: { ids.contains($0.id) }) { return self }
        var copy = self
        copy.inputs.project.audioMix = mix.hearing(only: solo)
        for i in copy.inputs.detailed.timeline.cutaways.indices { copy.inputs.detailed.timeline.cutaways[i].includeAudio = false }
        return copy
    }

    /// The content with the soloed row heard besides what is heard anyway: whose voices are to be enhanced while listening.
    public func enhancing(also solo: AudioSolo?) -> SessionContent {
        guard let solo, var mix = inputs.project.audioMix else { return self }
        switch solo {
        case .camera: mix.camera.muted = false
        case .tracks(let ids): for i in mix.tracks.indices where ids.contains(mix.tracks[i].id) { mix.tracks[i].level.muted = false }
        }
        var copy = self
        copy.inputs.project.audioMix = mix
        return copy
    }
}
