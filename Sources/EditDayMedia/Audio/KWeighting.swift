import Accelerate
import Foundation

/// BS.1770-4 K-weighting filter (stage 1 high shelf + stage 2 RLB high-pass), designed for any sample rate with
/// the bilinear-transform formulas (as in libebur128); at 48 kHz they reproduce the BS.1770 coefficient table.
enum KWeighting {
    /// Biquad coefficients `[b0, b1, b2, a1, a2]` (a0 normalized to 1).
    struct Biquad: Equatable {
        var b0, b1, b2, a1, a2: Double
        var array: [Double] { [b0, b1, b2, a1, a2] }
    }

    static func shelf(sampleRate fs: Double) -> Biquad {
        let f0 = 1681.974450955533
        let gainDB = 3.999843853973347
        let q = 0.7071752369554196
        let k = tan(Double.pi * f0 / fs)
        let vh = pow(10, gainDB / 20)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        return Biquad(
            b0: (vh + vb * k / q + k * k) / a0,
            b1: 2 * (k * k - vh) / a0,
            b2: (vh - vb * k / q + k * k) / a0,
            a1: 2 * (k * k - 1) / a0,
            a2: (1 - k / q + k * k) / a0)
    }

    static func highPass(sampleRate fs: Double) -> Biquad {
        let f0 = 38.13547087602444
        let q = 0.5003270373238773
        let k = tan(Double.pi * f0 / fs)
        let a0 = 1 + k / q + k * k
        return Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
    }

    /// K-weights one channel of an interleaved Float buffer (`channel` of `channels`) and returns the squared,
    /// filtered signal in Double precision.
    static func weightedSquares(
        _ samples: UnsafeBufferPointer<Float>, channel: Int, channels: Int, frames: Int, sampleRate: Double
    ) -> [Double] {
        guard frames > 0, let base = samples.baseAddress else { return [] }
        var input = [Double](repeating: 0, count: frames)
        input.withUnsafeMutableBufferPointer { dst in
            guard let d = dst.baseAddress else { return }
            vDSP_vspdp(base + channel, vDSP_Stride(channels), d, 1, vDSP_Length(frames))
        }
        let coeffs = shelf(sampleRate: sampleRate).array + highPass(sampleRate: sampleRate).array
        var output = [Double](repeating: 0, count: frames)
        guard let setup = vDSP_biquad_CreateSetupD(coeffs, 2) else { return output }
        defer { vDSP_biquad_DestroySetupD(setup) }
        var delay = [Double](repeating: 0, count: 2 * 2 + 2)
        input.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                vDSP_biquadD(setup, &delay, s, 1, d, 1, vDSP_Length(frames))
                vDSP_vsqD(d, 1, d, 1, vDSP_Length(frames))
            }
        }
        return output
    }
}
