import Foundation

/// Synchronizes two recordings of the same event using normalized log-energy envelopes.
public enum AudioAlignment {
    public enum Failure: LocalizedError {
        case noReliableMatch

        public var errorDescription: String? {
            "Could not find a unique audio match within 30 seconds. Adjust the clip position manually."
        }
    }

    /// Recording start relative to reference start, in seconds; a negative offset requires trimming its head.
    public static func offset(reference: URL, recording: URL) async throws -> Double {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let referenceWAV = directory.appendingPathComponent("reference.wav")
        let recordingWAV = directory.appendingPathComponent("recording.wav")
        try await AudioExtractor.extract(from: reference, to: referenceWAV)
        try await AudioExtractor.extract(from: recording, to: recordingWAV)
        return try match(reference: envelope(referenceWAV), recording: envelope(recordingWAV))
    }

    /// First 90 seconds, one log RMS measurement per 20 ms of mono PCM.
    private static func envelope(_ file: URL) throws -> [Double] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(AudioExtractor.headerSize))
        let window = AudioExtractor.sampleRate / 50
        let data = try handle.read(upToCount: AudioExtractor.sampleRate * 2 * 90) ?? Data()
        return data.withUnsafeBytes { bytes in
            var values: [Double] = []
            for frame in 0..<(bytes.count / (window * 2)) {
                var energy = 0.0
                for i in 0..<window {
                    let sample = bytes.loadUnaligned(fromByteOffset: 2 * (frame * window + i), as: Int16.self)
                    let level = Double(Int16(littleEndian: sample))
                    energy += level * level
                }
                values.append(log1p(energy / Double(window)))
            }
            return values
        }
    }

    static func match(reference: [Double], recording: [Double]) throws -> Double {
        let minimum = min(250, max(50, min(reference.count, recording.count) / 2))
        var peaks: [(lag: Int, score: Double)] = []
        for lag in -1500...1500 {
            try Task.checkCancellation()
            let a = max(0, lag), b = max(0, -lag)
            let count = min(reference.count - a, recording.count - b)
            guard count >= minimum else { continue }
            var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
            for i in 0..<count {
                let left = reference[a + i], right = recording[b + i]
                x += left; y += right; xx += left * left; yy += right * right; xy += left * right
            }
            let n = Double(count)
            let variance = max(0, xx - x*x/n) * max(0, yy - y*y/n)
            guard variance > 1e-8 else { continue }
            peaks.append((lag, (xy - x*y/n) / sqrt(variance)))
        }
        guard let best = peaks.max(by: { $0.score < $1.score }), best.score > 0.6,
              !peaks.contains(where: { abs($0.lag - best.lag) > 5 && $0.score > best.score - 0.06 })
        else { throw Failure.noReliableMatch }
        return Double(best.lag) / 50
    }
}
