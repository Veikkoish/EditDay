import Foundation

extension AudioExtractor {
    /// Copies `range` (seconds) of a WAV written by `extract` into a file of its own.
    public static func slice(_ range: ClosedRange<Double>, of wav: URL, to destination: URL) throws(MediaError) {
        do {
            let handle = try FileHandle(forReadingFrom: wav)
            defer { try? handle.close() }
            func sample(_ time: Double) -> Int { Int((max(0, time) * Double(sampleRate)).rounded()) }
            let first = sample(range.lowerBound)
            try handle.seek(toOffset: UInt64(headerSize + first * bytesPerSample))
            let data = try handle.read(upToCount: (sample(range.upperBound) - first) * bytesPerSample) ?? Data()
            try (wavHeader(dataBytes: data.count) + data).write(to: destination)
        } catch {
            throw .io(path: destination.path, message: error.localizedDescription)
        }
    }
}
