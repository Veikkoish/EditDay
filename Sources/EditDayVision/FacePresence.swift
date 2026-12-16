import CoreGraphics
import Foundation
import Vision

/// When a face is visible in a video.
public enum FacePresence {
    public struct Result: Sendable, Equatable {
        public var duration: Double
        /// Sorted, non-overlapping spans (seconds) in which a face was detected.
        public var present: [ClosedRange<Double>]
    }

    public static func ranges(url: URL, fps: Double = 5) async throws(VisionError) -> Result {
        guard fps > 0 else { throw .failed(message: "bad fps") }
        let sampled = try await FrameSampler.sample(url: url, every: 1 / fps, maxSide: 640) { image in
            await hasFace(image)
        }
        return Result(duration: sampled.duration,
                      present: merge(times: sampled.samples.filter(\.value).map(\.t), dt: 1 / fps, duration: sampled.duration))
    }

    public static func hasFace(_ image: CGImage) async -> Bool {
        await BlockingIO.run {
            let request = VNDetectFaceRectanglesRequest()
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            guard (try? handler.perform([request])) != nil else { return false }
            return (request.results ?? []).contains { $0.confidence >= 0.5 }
        }
    }

    /// Each sample time stands for `dt` seconds centered on it; touching samples join.
    static func merge(times: [Double], dt: Double, duration: Double) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for t in times.sorted() {
            let lo = max(0, t - dt / 2), hi = min(duration, t + dt / 2)
            guard lo <= hi else { continue }
            if let last = out.last, lo <= last.upperBound + dt * 0.01 {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, hi)
            } else {
                out.append(lo...hi)
            }
        }
        return out
    }
}
