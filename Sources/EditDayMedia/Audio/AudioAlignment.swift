import Accelerate
import Foundation

/// Synchronizes two recordings of the same event using normalized log-energy envelopes.
///
/// A coarse pass (20 ms steps) tries every offset at which the recordings overlap long enough; a fine pass then finds the
/// millisecond. Each offset is judged on at most `span` seconds of overlap, so long recordings stay quick.
public enum AudioAlignment {
    public enum Failure: LocalizedError {
        case noReliableMatch

        public var errorDescription: String? {
            "Could not find where the two recordings match. Adjust the clip position manually."
        }
    }

    static let coarse = 20
    static let span = 90 * 50
    /// Both recordings are read up to here (s).
    static let limit = 3600
    /// Offsets up to this far need less overlap to count: most recorders are started within half a minute.
    static let near = 30 * 50

    /// Recording start relative to reference start, in seconds; a negative offset requires trimming its head.
    public static func offset(reference: URL, recording: URL) async throws -> Double {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let referenceWAV = directory.appendingPathComponent("reference.wav")
        let recordingWAV = directory.appendingPathComponent("recording.wav")
        try await AudioExtractor.extract(from: reference, to: referenceWAV)
        try await AudioExtractor.extract(from: recording, to: recordingWAV)
        let a = try energy(referenceWAV), b = try energy(recordingWAV)
        let rough = try match(reference: envelope(a, step: coarse), recording: envelope(b, step: coarse))
        return refine(rough, reference: a, recording: b)
    }

    /// Energy of every millisecond of mono PCM.
    private static func energy(_ file: URL) throws -> [Double] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(AudioExtractor.headerSize))
        let window = AudioExtractor.sampleRate / 1000
        var values: [Double] = []
        for _ in 0..<limit {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: AudioExtractor.sampleRate * 2) ?? Data()
            let samples = data.withUnsafeBytes { bytes in
                (0..<bytes.count / 2).map { Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) }
            }
            for start in stride(from: 0, through: samples.count - window, by: window) {
                var sum = 0.0
                for i in start..<start + window { sum += samples[i] * samples[i] }
                values.append(sum / Double(window))
            }
            if data.count < AudioExtractor.sampleRate * 2 { break }
        }
        return values
    }

    /// Log energy over `step` ms, every `step` ms.
    private static func envelope(_ energy: [Double], step: Int) -> [Double] {
        (0..<energy.count / step).map { i in log1p(energy[i * step..<(i + 1) * step].reduce(0, +) / Double(step)) }
    }

    static func match(reference: [Double], recording: [Double]) throws -> Double {
        let shorter = min(reference.count, recording.count)
        let minimum = min(250, max(50, shorter / 2)), farMinimum = max(minimum, min(1000, shorter * 4 / 5))
        let score = Correlation(reference, recording)
        var peaks: [(lag: Int, score: Double)] = []
        for lag in -recording.count...max(reference.count, 1) {
            if lag % 256 == 0 { try Task.checkCancellation() }
            let count = min(reference.count - max(0, lag), recording.count - max(0, -lag))
            guard count >= (abs(lag) <= near ? minimum : farMinimum),
                  let value = score.at(max(0, lag), max(0, -lag), min(count, span)) else { continue }
            peaks.append((lag, value))
        }
        guard let best = peaks.max(by: { $0.score < $1.score }), best.score > 0.6,
              !peaks.contains(where: { abs($0.lag - best.lag) > 5 && $0.score > best.score - 0.06 })
        else { throw Failure.noReliableMatch }
        return Double(best.lag) / 50
    }

    /// The best millisecond within one coarse step of `rough`.
    static func refine(_ rough: Double, reference: [Double], recording: [Double]) -> Double {
        // 5 ms windows on every millisecond: fine enough to place, wide enough to ignore the phase of a voice.
        func smooth(_ x: [Double]) -> [Double] {
            guard x.count > 5 else { return [] }
            var sum = x[0..<5].reduce(0, +), out = [log1p(sum / 5)]
            out.reserveCapacity(x.count)
            for i in 5..<x.count { sum += x[i] - x[i - 5]; out.append(log1p(max(0, sum) / 5)) }
            return out
        }
        let a = smooth(reference), b = smooth(recording), middle = Int((rough * 1000).rounded())
        let score = Correlation(a, b)
        var best = (lag: middle, score: -1.0)
        for lag in middle - coarse - 5...middle + coarse + 5 {
            let i = max(0, lag), j = max(0, -lag), count = min(a.count - i, b.count - j, span * coarse)
            if count > 0, let value = score.at(i, j, count), value > best.score { best = (lag, value) }
        }
        return Double(best.lag) / 1000
    }

    /// Pearson correlation of two stretches, with running sums so each one costs a single dot product.
    private struct Correlation {
        let a: [Double], b: [Double]
        let sumA: [Double], sumB: [Double], squareA: [Double], squareB: [Double]

        init(_ x: [Double], _ y: [Double]) {
            // Centred first, so the running sums stay small and exact.
            func centred(_ v: [Double]) -> [Double] { let mean = v.reduce(0, +) / Double(max(1, v.count)); return v.map { $0 - mean } }
            func running(_ v: [Double]) -> [Double] { v.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1) } }
            a = centred(x); b = centred(y)
            sumA = running(a); sumB = running(b)
            squareA = running(a.map { $0 * $0 }); squareB = running(b.map { $0 * $0 })
        }

        func at(_ i: Int, _ j: Int, _ count: Int) -> Double? {
            let n = Double(count), x = sumA[i + count] - sumA[i], y = sumB[j + count] - sumB[j]
            let variance = max(0, squareA[i + count] - squareA[i] - x * x / n) * max(0, squareB[j + count] - squareB[j] - y * y / n)
            guard variance > 1e-6 else { return nil }
            var dot = 0.0
            a.withUnsafeBufferPointer { a in
                b.withUnsafeBufferPointer { b in
                    guard let p = a.baseAddress, let q = b.baseAddress else { return }
                    vDSP_dotprD(p + i, 1, q + j, 1, &dot, vDSP_Length(count))
                }
            }
            return (dot - x * y / n) / variance.squareRoot()
        }
    }
}
