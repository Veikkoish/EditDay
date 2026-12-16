import Accelerate
import Foundation

/// Finds silent ranges in a PCM WAV (e.g. the 16 kHz mono s16le files written by `AudioExtractor`).
///
/// RMS in 20 ms windows (dBFS, floored at −120). The "speech level" is the 95th percentile (p95) of the window levels
/// and the "noise floor" the 10th percentile (p10). Windows below
///
///     threshold = min(max(p10 + 6 dB, p95 + thresholdDB), p95 − 12 dB)
///
/// are silent: relative to speech (p95 − 40 dB by default) on clean recordings, but raised to just above the noise
/// floor on noisy (phone) audio whose floor sits above p95 − 40 dB, and never closer than 12 dB to the speech level
/// (so a recording that is mostly noise can't turn quiet speech into silence). Consecutive silent windows are merged
/// and runs of at least `minDuration` seconds are returned (in seconds, including leading/trailing silence). A file
/// with no signal at all (reference at the floor) is returned as one silent range.
public enum SilenceDetector {
    static let windowSeconds = 0.02
    static let floorDB = -120.0

    public static func detect(wav: URL, thresholdDB: Double = -40, minDuration: Double = 0.3)
        throws(AudioDSPError) -> [ClosedRange<Double>]
    {
        let pcm = try WAVReader.readMono(url: wav)
        return detect(samples: pcm.samples, sampleRate: pcm.sampleRate, thresholdDB: thresholdDB,
                      minDuration: minDuration)
    }

    static func detect(samples: [Float], sampleRate: Double, thresholdDB: Double, minDuration: Double)
        -> [ClosedRange<Double>]
    {
        let window = max(1, Int((sampleRate * windowSeconds).rounded()))
        let count = samples.count / window
        guard count > 0 else { return [] }
        let duration = Double(samples.count) / sampleRate
        var levels = [Double](repeating: floorDB, count: count)
        samples.withUnsafeBufferPointer { s in
            guard let base = s.baseAddress else { return }
            for i in 0..<count {
                var ms: Float = 0
                vDSP_measqv(base + i * window, 1, &ms, vDSP_Length(window))
                levels[i] = ms > 0 ? max(floorDB, 10 * log10(Double(ms))) : floorDB
            }
        }
        let sorted = levels.sorted()
        let reference = sorted[min(count - 1, Int(Double(count - 1) * 0.95))]
        if reference <= floorDB { return [0...duration] }
        let noiseFloor = sorted[min(count - 1, Int(Double(count - 1) * 0.10))]
        let threshold = min(max(noiseFloor + 6, reference + thresholdDB), reference - 12)

        var ranges: [ClosedRange<Double>] = []
        var runStart: Int?
        func close(_ end: Int) {
            guard let start = runStart else { return }
            let lower = Double(start * window) / sampleRate
            let upper = end == count ? duration : Double(end * window) / sampleRate
            if upper - lower >= minDuration { ranges.append(lower...upper) }
            runStart = nil
        }
        for i in 0..<count {
            if levels[i] < threshold {
                if runStart == nil { runStart = i }
            } else {
                close(i)
            }
        }
        close(count)
        return ranges
    }
}

/// Minimal RIFF/WAVE reader: PCM 16-bit or IEEE float 32-bit, any channel count (mixed down to mono).
enum WAVReader {
    struct Mono {
        var samples: [Float]
        var sampleRate: Double
    }

    static func readMono(url: URL) throws(AudioDSPError) -> Mono {
        let path = url.path
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw AudioDSPError.unreadable(path: path, message: error.localizedDescription)
        }
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        func tag(_ o: Int) -> String { String(decoding: bytes[o..<o + 4], as: UTF8.self) }
        guard bytes.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE" else {
            throw AudioDSPError.unsupportedFormat(path: path, message: "not a RIFF/WAVE file")
        }
        var offset = 12
        var format = 0, channels = 0, rate = 0, bits = 0
        var dataRange: Range<Int>?
        while offset + 8 <= bytes.count {
            let id = tag(offset)
            let size = u32(offset + 4)
            let body = offset + 8
            if id == "fmt ", body + 16 <= bytes.count {
                format = u16(body)
                channels = u16(body + 2)
                rate = u32(body + 4)
                bits = u16(body + 14)
                if format == 0xFFFE, size >= 26, body + 26 <= bytes.count { format = u16(body + 24) }
            } else if id == "data" {
                dataRange = body..<min(bytes.count, body + size)
                break
            }
            offset = body + size + (size & 1)
        }
        guard let range = dataRange, channels > 0, rate > 0 else {
            throw AudioDSPError.unsupportedFormat(path: path, message: "missing fmt or data chunk")
        }
        let interleaved: [Float]
        switch (format, bits) {
        case (1, 16):
            let n = range.count / 2
            var ints = [Int16](repeating: 0, count: n)
            ints.withUnsafeMutableBytes { dst in
                bytes.withUnsafeBytes { src in
                    dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: src[range.lowerBound..<range.lowerBound + n * 2]))
                }
            }
            var floats = [Float](repeating: 0, count: n)
            vDSP.convertElements(of: ints.map { Int16(littleEndian: $0) }, to: &floats)
            vDSP.multiply(1 / 32768, floats, result: &floats)
            interleaved = floats
        case (3, 32):
            let n = range.count / 4
            var floats = [Float](repeating: 0, count: n)
            floats.withUnsafeMutableBytes { dst in
                bytes.withUnsafeBytes { src in
                    dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: src[range.lowerBound..<range.lowerBound + n * 4]))
                }
            }
            interleaved = floats
        default:
            throw AudioDSPError.unsupportedFormat(path: path, message: "format \(format) / \(bits) bit")
        }
        guard channels > 1 else { return Mono(samples: interleaved, sampleRate: Double(rate)) }
        let frames = interleaved.count / channels
        var mono = [Float](repeating: 0, count: frames)
        interleaved.withUnsafeBufferPointer { src in
            mono.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                for c in 0..<channels {
                    vDSP_vadd(s + c, vDSP_Stride(channels), d, 1, d, 1, vDSP_Length(frames))
                }
                var scale = 1 / Float(channels)
                vDSP_vsmul(d, 1, &scale, d, 1, vDSP_Length(frames))
            }
        }
        return Mono(samples: mono, sampleRate: Double(rate))
    }
}
