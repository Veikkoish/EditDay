import Accelerate
import Foundation

/// Look-ahead, true-peak-aware brickwall limiter (offline, whole buffer).
///
/// Detector: per-frame peak of the 4× oversampled signal (`TruePeak.envelope`), linked across channels.
/// Gain computer: required gain `min(1, target / peak)`; a sliding minimum over the look-ahead window (5 ms)
/// followed by a box average of the same length gives an attack ramp that completes within the look-ahead and is
/// provably ≤ the required gain at every frame; then a one-pole release (~50 ms). Because the audio is processed
/// offline, the look-ahead needs no added latency. The target sits 0.1 dB under the ceiling; if gain modulation
/// still leaves the oversampled peak above the ceiling, a further pass runs (at most 4).
public enum Limiter {
    static let lookAheadSeconds = 0.005
    static let releaseSeconds = 0.05
    static let marginDB = 0.1

    public static func process(_ samples: inout [Float], sampleRate: Double, channels: Int = 1, ceilingDBTP: Double) {
        let channels = max(1, channels)
        let frames = samples.count / channels
        guard frames > 0, sampleRate > 0 else { return }
        let ceiling = Float(DSP.dbToAmplitude(ceilingDBTP))
        var margin = marginDB
        for _ in 0..<4 {
            let peak = samples.withUnsafeBufferPointer { TruePeak.peak($0, channels: channels, frames: frames) }
            guard peak > ceiling else { return }
            let target = Float(DSP.dbToAmplitude(ceilingDBTP - margin))
            let gain = gainCurve(samples, sampleRate: sampleRate, channels: channels, frames: frames, target: target)
            apply(gain, to: &samples, channels: channels, frames: frames)
            margin += 0.1
        }
        // Fallback (not expected to trigger): static gain so the contract "true peak ≤ ceiling" always holds.
        let peak = samples.withUnsafeBufferPointer { TruePeak.peak($0, channels: channels, frames: frames) }
        if peak > ceiling { vDSP.multiply(ceiling / peak, samples, result: &samples) }
    }

    static func gainCurve(_ samples: [Float], sampleRate: Double, channels: Int, frames: Int, target: Float) -> [Float] {
        var required = samples.withUnsafeBufferPointer { TruePeak.envelope($0, channels: channels, frames: frames) }
        // required = min(1, target / max(env, tiny))
        var tiny: Float = 1e-9
        var one: Float = 1
        var t = target
        required.withUnsafeMutableBufferPointer { r in
            guard let rb = r.baseAddress else { return }
            let n = vDSP_Length(frames)
            vDSP_vthr(rb, 1, &tiny, rb, 1, n)
            vDSP_svdiv(&t, rb, 1, rb, 1, n)
            vDSP_vclip(rb, 1, &tiny, &one, rb, 1, n)
        }

        let window = max(1, Int((sampleRate * lookAheadSeconds).rounded()))
        // Sliding min over [n, n + window − 1] (as −max(−g)), input padded with 1s at the end.
        var negated = [Float](repeating: -1, count: frames + window - 1)
        var held = [Float](repeating: 0, count: frames)
        required.withUnsafeBufferPointer { r in
            negated.withUnsafeMutableBufferPointer { ng in
                held.withUnsafeMutableBufferPointer { h in
                    guard let rb = r.baseAddress, let nb = ng.baseAddress, let hb = h.baseAddress else { return }
                    vDSP_vneg(rb, 1, nb, 1, vDSP_Length(frames))
                    vDSP_vswmax(nb, 1, hb, 1, vDSP_Length(frames), vDSP_Length(window))
                    vDSP_vneg(hb, 1, hb, 1, vDSP_Length(frames))
                }
            }
        }
        // Box average of held over [n − window + 1, n], padded at the start with held[0] (≤ required[n] for every
        // n < window, so peaks in the first look-ahead window are limited too): every term ≤ required[n].
        var padded = [Float](repeating: held[0], count: frames + window - 1)
        padded.replaceSubrange((window - 1)..<(window - 1 + frames), with: held)
        var smoothed = [Float](repeating: 0, count: frames)
        let box = [Float](repeating: 1 / Float(window), count: window)
        padded.withUnsafeBufferPointer { p in
            box.withUnsafeBufferPointer { b in
                smoothed.withUnsafeMutableBufferPointer { s in
                    guard let pb = p.baseAddress, let bb = b.baseAddress, let sb = s.baseAddress else { return }
                    vDSP_conv(pb, 1, bb, 1, sb, 1, vDSP_Length(frames), vDSP_Length(window))
                }
            }
        }

        // One-pole release, never above the smoothed (safe) gain.
        let coefficient = Float(exp(-1 / (sampleRate * releaseSeconds)))
        smoothed.withUnsafeMutableBufferPointer { s in
            var previous: Float = 1
            for i in 0..<frames {
                let safe = s[i]
                let released = safe - (safe - previous) * coefficient
                let g = safe < previous ? safe : min(safe, released)
                s[i] = g
                previous = g
            }
        }
        return smoothed
    }

    static func apply(_ gain: [Float], to samples: inout [Float], channels: Int, frames: Int) {
        gain.withUnsafeBufferPointer { g in
            samples.withUnsafeMutableBufferPointer { s in
                guard let gb = g.baseAddress, let sb = s.baseAddress else { return }
                for c in 0..<channels {
                    vDSP_vmul(sb + c, vDSP_Stride(channels), gb, 1, sb + c, vDSP_Stride(channels),
                              vDSP_Length(frames))
                }
            }
        }
    }
}
