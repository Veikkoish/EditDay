import AVFoundation
import CoreGraphics
import Foundation

/// Sample times and hover mapping for scrubbing a media tile. Pure math, no decoding.
public struct HoverScrubPlan: Sendable, Equatable {
    public let duration: Double
    /// Times are the centres of equal slices, so the left edge shows the start and the right edge the end.
    public let times: [Double]

    /// `fps` frames per second of footage, but never more than `maxFrames`: long clips spread the same budget wider.
    public init(duration: Double, fps: Double = 4, maxFrames: Int = 120) {
        guard duration.isFinite, duration > 0, fps.isFinite, fps > 0, maxFrames > 0 else {
            self.duration = 0
            times = []
            return
        }
        let count = max(1, min(maxFrames, Int((duration * fps).rounded(.up))))
        self.duration = duration
        let first = 0.0, last = max(0, duration - 1.0 / 30)
        times = (0..<count).map { index in
            count == 1 ? first : first + (last - first) * Double(index) / Double(count - 1)
        }
    }

    /// Frame index under a horizontal hover position, 0 at the left edge and 1 at the right.
    public func index(at fraction: Double) -> Int? {
        guard !times.isEmpty else { return nil }
        let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
        return min(times.count - 1, Int(clamped * Double(times.count)))
    }

    /// Coarse-to-fine passes, each ascending: a whole-clip preview comes first, then gaps fill in.
    /// Ascending order inside a pass keeps the decoder moving forward through each GOP.
    public var passes: [[Int]] {
        guard !times.isEmpty else { return [] }
        var stride = 1
        while stride * 8 < times.count { stride *= 2 }
        var seen = Set<Int>()
        var result: [[Int]] = []
        while stride >= 1 {
            let pass = Swift.stride(from: 0, to: times.count, by: stride).filter { seen.insert($0).inserted }
            if !pass.isEmpty { result.append(pass) }
            stride /= 2
        }
        return result
    }
}

/// Decoded scrub frames for one file; missing entries are still loading.
public struct HoverScrubStrip: Sendable {
    public let plan: HoverScrubPlan
    public var frames: [Int: CGImage]

    public init(plan: HoverScrubPlan, frames: [Int: CGImage] = [:]) {
        self.plan = plan
        self.frames = frames
    }

    public var isComplete: Bool { frames.count == plan.times.count }
    var bytes: Int { frames.values.reduce(0) { $0 + $1.bytesPerRow * $1.height } }

    /// The frame under the cursor, or the nearest decoded one while the rest load.
    public func frame(at fraction: Double) -> CGImage? {
        guard let wanted = plan.index(at: fraction) else { return nil }
        if let exact = frames[wanted] { return exact }
        return frames.min { abs($0.key - wanted) < abs($1.key - wanted) }?.value
    }
}

/// Small in-memory frames pulled straight from the file (no re-encode, nothing on disk),
/// kept in a least-recently-used cache bounded by decoded bytes.
public actor HoverScrubFrames {
    public static let shared = HoverScrubFrames()

    private let maxBytes: Int
    private var strips: [URL: HoverScrubStrip] = [:]
    private var recent: [URL] = []

    public init(maxBytes: Int = 64 << 20) { self.maxBytes = maxBytes }

    /// Already decoded frames, if any; marks the file as recently used.
    public func cached(_ url: URL) -> HoverScrubStrip? {
        guard let strip = strips[url] else { return nil }
        touch(url)
        return strip
    }

    /// Yields a growing strip as frames decode; resumes from cached frames. Cancelling keeps what loaded.
    public func load(_ url: URL, maxSize: Int = 240, fps: Double = 4, maxFrames: Int = 120) -> AsyncStream<HoverScrubStrip> {
        AsyncStream { continuation in
            let task = Task {
                await self.decode(url, maxSize: maxSize, fps: fps, maxFrames: maxFrames, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func decode(_ url: URL, maxSize: Int, fps: Double, maxFrames: Int,
                        continuation: AsyncStream<HoverScrubStrip>.Continuation) async {
        let asset = AVURLAsset(url: url)
        var strip: HoverScrubStrip
        if let existing = cached(url) {
            strip = existing
        } else {
            guard let duration = try? await asset.load(.duration).seconds,
                  (try? await asset.loadTracks(withMediaType: .video).isEmpty) == false else { return }
            strip = HoverScrubStrip(plan: HoverScrubPlan(duration: duration, fps: fps, maxFrames: maxFrames))
        }
        continuation.yield(strip)
        guard !strip.isComplete, !strip.plan.times.isEmpty else { return }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSize, height: maxSize)
        // Half a slice either way: the decoder may hand back a nearby frame it already has.
        let slack = CMTime(seconds: strip.plan.duration / Double(strip.plan.times.count) / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack
        for pass in strip.plan.passes {
            let missing = pass.filter { strip.frames[$0] == nil }
            guard !missing.isEmpty else { continue }
            let requested = missing.map { CMTime(seconds: strip.plan.times[$0], preferredTimescale: 600) }
            let indexByTime = Dictionary(zip(requested.map(\.value), missing), uniquingKeysWith: { first, _ in first })
            for await result in generator.images(for: requested) {
                if Task.isCancelled { break }
                guard let image = try? result.image, let index = indexByTime[result.requestedTime.value] else { continue }
                strip.frames[index] = image
                continuation.yield(strip)
            }
            store(url, strip)
            if Task.isCancelled { return }
        }
    }

    private func store(_ url: URL, _ strip: HoverScrubStrip) {
        strips[url] = strip
        touch(url)
        var total = strips.values.reduce(0) { $0 + $1.bytes }
        // Never evict the file just stored, even if it alone exceeds the budget.
        while total > maxBytes, recent.count > 1, let oldest = recent.first {
            total -= strips[oldest]?.bytes ?? 0
            strips[oldest] = nil
            recent.removeFirst()
        }
    }

    private func touch(_ url: URL) {
        recent.removeAll { $0 == url }
        recent.append(url)
    }

    func cachedURLs() -> [URL] { recent }
}
