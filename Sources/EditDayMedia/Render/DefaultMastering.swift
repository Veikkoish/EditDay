import Foundation

/// Production mastering: T2's BS.1770 `LoudnessMeter` and true-peak `Limiter`.
struct DefaultMastering: AudioMastering {
    func measure(samples: [Float], sampleRate: Double, channels: Int) -> Loudness {
        LoudnessMeter.measure(samples: samples, sampleRate: sampleRate, channels: channels)
    }

    func measure(file: URL) async throws(RenderError) -> Loudness {
        do {
            return try await LoudnessMeter.measure(file: file)
        } catch {
            throw .reader("loudness of \(file.lastPathComponent): \(error)")
        }
    }

    func limit(_ samples: inout [Float], sampleRate: Double, channels: Int, ceilingDBTP: Double) {
        Limiter.process(&samples, sampleRate: sampleRate, channels: channels, ceilingDBTP: ceilingDBTP)
    }
}
