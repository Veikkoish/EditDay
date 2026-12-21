import AVFoundation
import EditDayCore
import Foundation

/// The edited timeline's sound as a file, before loudness mastering. Used for speech recognition.
public enum TimelineAudio {
    /// Writes 16 kHz mono WAV (what `AudioExtractor` makes) and returns its duration. Output time 0 = file time 0.
    public static func write(timeline: RenderTimeline, sources: [String: URL], cutawayAssets: [String: URL],
                             audio: ProjectAudio?, projectDir: URL, to destination: URL) async throws(RenderError) -> Double {
        let built = try await CompositionBuilder.build(
            timeline: timeline, sources: sources, cutawayAssets: cutawayAssets, renderSize: CGSize(width: 270, height: 480),
            renderID: UUID(), audio: audio, projectDir: projectDir)
        let frames = Int((timeline.duration * AudioPass.sampleRate).rounded())
        let channels = built.audioChannels
        let samples = try await AudioPass.read(built, frames: frames)
        let mixed = destination.deletingLastPathComponent().appendingPathComponent(".timeline-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: mixed) }
        do {
            try FileManager.default.createDirectory(at: mixed.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeMono(samples, channels: channels, to: mixed)
            // The extractor reuses a newer file; this one must always be rebuilt.
            try? FileManager.default.removeItem(at: destination)
            return try await AudioExtractor.extract(from: mixed, to: destination)
        } catch let error as RenderError { throw error }
        catch { throw .writer(path: destination.path, message: error.localizedDescription) }
    }

    private static func writeMono(_ samples: [Float], channels: Int, to url: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: AudioPass.sampleRate, channels: 1) else {
            throw RenderError.writer(path: url.path, message: "no mono audio format")
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let total = samples.count / max(1, channels), chunk = 48_000
        for start in stride(from: 0, to: total, by: chunk) {
            let count = min(chunk, total - start)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let out = buffer.floatChannelData?[0] else {
                throw RenderError.writer(path: url.path, message: "no audio buffer")
            }
            for i in 0..<count {
                var sum: Float = 0
                for c in 0..<channels { sum += samples[(start + i) * channels + c] }
                out[i] = sum / Float(channels)
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
        }
    }
}
