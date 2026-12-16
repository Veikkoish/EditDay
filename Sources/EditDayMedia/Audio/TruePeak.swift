import Accelerate
import Foundation

/// 4× polyphase FIR oversampler used for true-peak measurement (BS.1770-4 Annex 2 style) and the limiter's
/// detector. The prototype is a 65-tap Kaiser-windowed sinc (cutoff at the input Nyquist), split into 4 phases of
/// 17 taps; each phase is normalized to unity DC gain. Phase 0 is the centre tap, so it reproduces the input
/// samples; phases 1…3 interpolate at +¼, +½, +¾ sample. The group delay is compensated: `phases[p][t]` is the
/// interpolated value at time `t + p/4`.
enum TruePeak {
    static let factor = 4
    static let tapsPerPhase = 17
    static let halfSpan = 8  // input samples on each side of the centre tap

    /// Phase filters, each `tapsPerPhase` long, tap k weighting input sample `t + halfSpan − k`.
    static let phaseFilters: [[Float]] = {
        let length = factor * (tapsPerPhase - 1) + 1  // 65
        let centre = Double(length - 1) / 2
        let beta = 7.0
        func i0(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0
            for k in 1..<40 {
                term *= (x / (2 * Double(k))) * (x / (2 * Double(k)))
                sum += term
            }
            return sum
        }
        var h = [Double](repeating: 0, count: length)
        for j in 0..<length {
            let x = (Double(j) - centre) / Double(factor)
            let sinc = x == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
            let r = (Double(j) - centre) / centre
            let window = i0(beta * (1 - r * r).squareRoot()) / i0(beta)
            h[j] = sinc * window
        }
        return (0..<factor).map { p in
            var taps = [Double](repeating: 0, count: tapsPerPhase)
            for k in 0..<tapsPerPhase where p + factor * k < length { taps[k] = h[p + factor * k] }
            let sum = taps.reduce(0, +)
            return taps.map { Float($0 / sum) }
        }
    }()

    /// Calls `body(p, values)` for each phase p, where `values[t]` is the interpolated signal at `t + p/4` for one
    /// channel of an interleaved buffer. The buffer passed to `body` is reused between phases.
    static func forEachPhase(
        _ samples: UnsafeBufferPointer<Float>, channel: Int, channels: Int, frames: Int,
        _ body: (Int, UnsafeBufferPointer<Float>) -> Void
    ) {
        guard frames > 0, let base = samples.baseAddress else { return }
        let pad = halfSpan
        var padded = [Float](repeating: 0, count: frames + 2 * pad)
        padded.withUnsafeMutableBufferPointer { dst in
            guard let d = dst.baseAddress else { return }
            var zero: Float = 0
            vDSP_vsadd(base + channel, vDSP_Stride(channels), &zero, d + pad, 1, vDSP_Length(frames))
        }
        var out = [Float](repeating: 0, count: frames)
        padded.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                for (p, filter) in phaseFilters.enumerated() {
                    filter.withUnsafeBufferPointer { f in
                        guard let fb = f.baseAddress else { return }
                        // Negative filter stride = convolution: d[t] = Σ_k f[k]·s[t + 16 − k] = Σ_k f[k]·x[t + 8 − k].
                        vDSP_conv(s, 1, fb + (tapsPerPhase - 1), -1, d, 1,
                                  vDSP_Length(frames), vDSP_Length(tapsPerPhase))
                    }
                    body(p, UnsafeBufferPointer(dst))
                }
            }
        }
    }

    /// Linear true peak (max |·| over all channels and oversampled positions, never below the sample peak).
    static func peak(_ samples: UnsafeBufferPointer<Float>, channels: Int, frames: Int) -> Float {
        var result: Float = 0
        for c in 0..<channels {
            forEachPhase(samples, channel: c, channels: channels, frames: frames) { _, values in
                guard let v = values.baseAddress else { return }
                var m: Float = 0
                vDSP_maxmgv(v, 1, &m, vDSP_Length(frames))
                result = max(result, m)
            }
        }
        return result
    }

    /// Per-frame detector: max over channels of |x| at t, t+¼, t+½, t+¾ (the interval [t, t+1)).
    static func envelope(_ samples: UnsafeBufferPointer<Float>, channels: Int, frames: Int) -> [Float] {
        var env = [Float](repeating: 0, count: frames)
        var mag = [Float](repeating: 0, count: frames)
        env.withUnsafeMutableBufferPointer { e in
            mag.withUnsafeMutableBufferPointer { m in
                guard let eb = e.baseAddress, let mb = m.baseAddress else { return }
                for c in 0..<channels {
                    forEachPhase(samples, channel: c, channels: channels, frames: frames) { _, values in
                        guard let v = values.baseAddress else { return }
                        vDSP_vabs(v, 1, mb, 1, vDSP_Length(frames))
                        vDSP_vmax(eb, 1, mb, 1, eb, 1, vDSP_Length(frames))
                    }
                }
            }
        }
        return env
    }
}
