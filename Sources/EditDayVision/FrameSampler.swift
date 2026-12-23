import AVFoundation
import CoreGraphics
import Foundation

/// Decodes frames of a video at a fixed interval and maps each one through `transform` as soon as it is decoded,
/// so only a few images are alive at a time (a 40-minute recording at 1 fps would not fit in memory otherwise).
public enum FrameSampler {
    public struct Sample<Value: Sendable>: Sendable {
        /// Requested time, seconds.
        public var t: Double
        public var value: Value
    }

    public struct Result<Value: Sendable>: Sendable {
        public var duration: Double
        /// Sorted by time. Frames that could not be decoded are left out.
        public var samples: [Sample<Value>]
    }

    /// Times are `every/2, 3·every/2, …` below the duration. `maxSide` bounds the decoded image's longer side.
    public static func sample<Value: Sendable>(
        url: URL, every: Double, maxSide: Int, concurrency: Int = 4,
        transform: @escaping @Sendable (CGImage) async -> Value
    ) async throws(VisionError) -> Result<Value> {
        let duration: Double
        do {
            duration = try await AVURLAsset(url: url).load(.duration).seconds
        } catch {
            throw .unreadable(path: url.path, message: error.localizedDescription)
        }
        guard duration.isFinite, duration > 0, every > 0 else { throw .failed(message: "bad duration or interval") }
        var times = Array(stride(from: every / 2, to: duration, by: every))
        if times.isEmpty { times = [duration / 2] }
        // Contiguous chunks: each generator decodes forward through its own part of the file.
        let chunk = max(1, (times.count + concurrency - 1) / max(1, concurrency))
        let tolerance = min(0.25, every / 4)
        let samples = await withTaskGroup(of: [Sample<Value>].self) { group in
            for start in stride(from: 0, to: times.count, by: chunk) {
                let part = Array(times[start..<min(start + chunk, times.count)])
                group.addTask {
                    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    gen.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 600)
                    gen.requestedTimeToleranceAfter = CMTime(seconds: tolerance, preferredTimescale: 600)
                    gen.appliesPreferredTrackTransform = true
                    gen.maximumSize = CGSize(width: maxSide, height: maxSide)
                    var out: [Sample<Value>] = []
                    for t in part {
                        if Task.isCancelled { break }
                        guard let image = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { continue }
                        out.append(Sample(t: t, value: await transform(image)))
                    }
                    return out
                }
            }
            var all: [Sample<Value>] = []
            for await part in group { all += part }
            return all.sorted { $0.t < $1.t }
        }
        if Task.isCancelled { throw .failed(message: "cancelled") }
        guard !samples.isEmpty else { throw .failed(message: "no frames could be decoded") }
        return Result(duration: duration, samples: samples)
    }
}
