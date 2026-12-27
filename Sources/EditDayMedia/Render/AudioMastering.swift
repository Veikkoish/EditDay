import EditDayCore
import Foundation

/// Measurement + limiting seam used by the Exporter (the DSP lives in `Audio/`, owned by T2).
protocol AudioMastering: Sendable {
    func measure(samples: [Float], sampleRate: Double, channels: Int) -> Loudness
    func measure(file: URL) async throws(RenderError) -> Loudness
    func limit(_ samples: inout [Float], sampleRate: Double, channels: Int, ceilingDBTP: Double)
}

extension AudioTarget {
    /// What an export does to sound measured at `loudness`, before limiting.
    public func gainDB(for loudness: Loudness) -> Double { GainRule.gainDB(measured: loudness, target: self) }
}

enum GainRule {
    /// Upper bound on make-up gain so near-silent input is not blown up into noise.
    static let maxGainDB = 40.0

    /// Gain to reach `target.integratedLUFS`. Unless the target `turnsDown`, never makes the output quieter than the
    /// input: an input louder than the target keeps 0 dB gain, and the limiter (not a negative gain) enforces the true-peak ceiling.
    /// Silence (integrated at the −70 gate) gets 0 dB.
    static func gainDB(measured: Loudness, target: AudioTarget) -> Double {
        guard measured.integratedLUFS > -69.9 else { return 0 }
        let wanted = target.integratedLUFS - measured.integratedLUFS
        return min(target.turnsDown == true ? wanted : max(wanted, 0), maxGainDB)
    }
}
