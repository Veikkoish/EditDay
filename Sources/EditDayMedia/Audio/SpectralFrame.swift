import Accelerate
import Foundation

/// One Hann-windowed real FFT of a fixed size, reused frame after frame. Not thread safe: make one per task.
/// Powers are scaled so that their sum is the frame's mean square, i.e. comparable to dBFS.
final class SpectralFrame {
    let size: Int
    var bins: Int { size / 2 }
    let window: [Float]
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let powerScale: Float
    private var work: [Float]
    private(set) var real: [Float]
    private(set) var imag: [Float]

    /// `size` is a power of two.
    init(size: Int) throws(MediaError) {
        self.size = size
        log2n = vDSP_Length(size.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            throw .io(path: "FFT", message: "not enough memory")
        }
        self.setup = setup
        // Periodic Hann, so that overlapping squared windows add up to a constant.
        window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size))) }
        // `vDSP_fft_zrip` returns twice the DFT; one-sided spectrum; Σw² = 3/8·N.
        powerScale = Float(2 / (4 * Double(size) * Double(size) * 0.375))
        work = [Float](repeating: 0, count: size)
        real = [Float](repeating: 0, count: size / 2)
        imag = [Float](repeating: 0, count: size / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    static func hertz(bin: Double, size: Int) -> Double { bin * SoundReader.rate / Double(size) }

    /// Transforms the `size` samples from `start` in one channel of `samples` (out-of-range samples count as zero).
    func forward(_ samples: [Float], start: Int, channel: Int = 0, channels: Int = 1) {
        let frames = samples.count / channels
        if start >= 0, start + size <= frames {
            samples.withUnsafeBufferPointer { s in
                guard let base = s.baseAddress else { return }
                vDSP_vmul(base + start * channels + channel, vDSP_Stride(channels), window, 1, &work, 1, vDSP_Length(size))
            }
        } else {
            for i in 0..<size {
                let at = start + i
                work[i] = at >= 0 && at < frames ? samples[at * channels + channel] * window[i] : 0
            }
        }
        transform(FFTDirection(FFT_FORWARD))
    }

    /// Adds the power of the last `forward` to `out`. The first bin (DC) counts as zero.
    func addPower(to out: inout [Float], weight: Float = 1) {
        let scale = powerScale * weight
        for k in 1..<bins { out[k] += (real[k] * real[k] + imag[k] * imag[k]) * scale }
    }

    /// Multiplies the spectrum by `gain` (one value per bin), returns to time and overlap-adds into one channel of
    /// `out` at `start` with the synthesis window. `scale` undoes the overlap.
    func addInverse(gain: [Float], scale: Float, to out: inout [Float], start: Int, channel: Int, channels: Int) {
        let nyquist = imag[0] * gain[bins - 1]
        vDSP.multiply(real, gain, result: &real)
        vDSP.multiply(imag, gain, result: &imag)
        imag[0] = nyquist
        transform(FFTDirection(FFT_INVERSE))
        let factor = scale / Float(2 * size), frames = out.count / channels
        for i in max(0, -start)..<max(max(0, -start), min(size, frames - start)) {
            out[(start + i) * channels + channel] += work[i] * window[i] * factor
        }
    }

    private func transform(_ direction: FFTDirection) {
        let half = vDSP_Length(size / 2)
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                work.withUnsafeMutableBytes { raw in
                    guard let r = re.baseAddress, let i = im.baseAddress,
                          let w = raw.bindMemory(to: DSPComplex.self).baseAddress else { return }
                    var split = DSPSplitComplex(realp: r, imagp: i)
                    if direction == FFTDirection(FFT_FORWARD) {
                        vDSP_ctoz(w, 2, &split, 1, half)
                        vDSP_fft_zrip(setup, &split, 1, log2n, direction)
                    } else {
                        vDSP_fft_zrip(setup, &split, 1, log2n, direction)
                        vDSP_ztoc(&split, 1, w, 2, half)
                    }
                }
            }
        }
    }
}
