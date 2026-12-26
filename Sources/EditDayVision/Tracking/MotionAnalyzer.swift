import CoreVideo
import EditDayCore
import Foundation
import Synchronization
import Vision

/// Measures how the camera moved: one movement per frame of the whole file. People are left out, or a steadied picture
/// would sway against whoever is speaking.
public struct MotionAnalyzer: Sendable {
    /// Bigger frames than for marks: what is left over here shakes the whole picture.
    static let longSide = 800
    static let points = 160
    /// Frames nothing was recognised in, before the picture is taken for a new one.
    static let patience = 6

    public init() {}

    public func analyze(url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws(VisionError) -> CameraMotion {
        let video = GrayVideo(url: url, longSide: Self.longSide), info = try await video.info()
        let run = Mutex(Walk())
        try await video.read(info.range, info: info) { frame in
            run.withLock { $0.add(frame) }
            progress?(min(1, (frame.time - info.range.lowerBound) / max(0.001, info.range.upperBound - info.range.lowerBound)))
            return true
        }
        if Task.isCancelled { throw .failed(message: "cancelled") }
        let frames = run.withLock { $0.finish() }
        guard !frames.isEmpty else { throw .unreadable(path: url.path, message: "no frames") }
        return CameraMotion(aspect: info.size.height / max(1, info.size.width), frames: frames)
    }

    /// One pass through the file.
    private struct Walk {
        private var follower: Follower?
        private var run = 0
        private var out: [CameraMotion.Frame] = []
        /// Frames since the picture was last recognised.
        private var waiting: [GrayFrame] = []

        mutating func add(_ frame: GrayFrame) {
            guard follower != nil else { return start(at: frame) }
            if let fit = follower?.step(to: frame) {
                bridge(to: fit.map, frame)
                return append(frame, fit.map)
            }
            waiting.append(frame)
            if waiting.count > MotionAnalyzer.patience { startOver() }
        }

        mutating func finish() -> [CameraMotion.Frame] {
            if !waiting.isEmpty { startOver() }
            return out
        }

        private mutating func append(_ frame: GrayFrame, _ map: AffineMap?) {
            let unit = 1 / Double(frame.width)
            guard out.last.map({ $0.time < frame.time }) ?? true else { return }
            out.append(.init(time: frame.time, run: run, map: map?.scaled(x: unit, y: unit)))
        }

        private mutating func start(at frame: GrayFrame) {
            if out.last?.map != nil { run += 1 }
            let points = MotionAnalyzer.choose(in: frame)
            // Too little to go by: this frame is lost, the next one may be better.
            guard points.count >= 12 else { return append(frame, nil) }
            follower = Follower(start: frame, points: points, renewsWhenFew: true, affine: false) { frame, _ in MotionAnalyzer.choose(in: frame) }
            append(frame, .identity)
        }

        /// A few blurred frames lie between what came before and after.
        private mutating func bridge(to map: AffineMap, _ frame: GrayFrame) {
            defer { waiting = [] }
            guard !waiting.isEmpty, let last = out.last, let from = last.map else { return }
            let before = from.scaled(x: Double(frame.width), y: Double(frame.width))
            for lost in waiting {
                append(lost, .mix(before, map, (lost.time - last.time) / max(1e-6, frame.time - last.time)))
            }
        }

        /// The picture did not come back: after a hard cut the new one can be followed from its first frame.
        private mutating func startOver() {
            let frames = waiting
            waiting = []; follower = nil
            for (n, frame) in frames.enumerated() {
                guard follower != nil else { start(at: frame); continue }
                if let fit = follower?.step(to: frame) { append(frame, fit.map) } else {
                    // Not one new picture either.
                    follower = nil
                    append(frame, nil)
                    for rest in frames[(n + 1)...] { append(rest, nil) }
                    return
                }
            }
        }
    }

    // MARK: - Points

    static func choose(in frame: GrayFrame) -> [PicturePoint] {
        let people = PeopleMask(frame), side = min(frame.width, frame.height)
        var found: [PicturePoint] = []
        // A plain wall has few places to hold on to: then those close together count as well. Never the straight edge of a
        // door or a shelf: along it a point is as good as the next, and the picture would jump.
        for part in [22, 60] {
            found = CornerPoints.find(in: frame.levels[0], count: points, spacing: max(6, side / part), roundness: 0.05) { x, y in !people.covers(x, y) }
            if found.count >= 60 { break }
        }
        return found
    }

    /// Where people are in a small grey frame; nobody when Vision finds none or fails.
    private struct PeopleMask {
        private var width = 0, height = 0, pixels: [UInt8] = []
        private let sx: Double, sy: Double

        init(_ frame: GrayFrame) {
            sx = 1 / Double(frame.width); sy = 1 / Double(frame.height)
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, frame.width, frame.height, kCVPixelFormatType_OneComponent8, nil, &buffer)
            guard let buffer else { return }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) {
                let row = CVPixelBufferGetBytesPerRow(buffer), source = frame.levels[0].pixels
                for y in 0..<frame.height {
                    for x in 0..<frame.width { base[y * row + x] = UInt8(min(255, max(0, source[y * frame.width + x]))) }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .balanced
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            guard (try? VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])) != nil,
                  let mask = request.results?.first?.pixelBuffer else { return }
            CVPixelBufferLockBaseAddress(mask, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(mask)?.assumingMemoryBound(to: UInt8.self) else { return }
            let row = CVPixelBufferGetBytesPerRow(mask)
            width = CVPixelBufferGetWidth(mask); height = CVPixelBufferGetHeight(mask)
            pixels = (0..<height).flatMap { y in (0..<width).map { base[y * row + $0] } }
        }

        /// A little around them too: hair, and the edge that moves with them.
        func covers(_ x: Double, _ y: Double) -> Bool {
            guard width > 0, height > 0 else { return false }
            let near = max(1, width / 32)
            let cx = Int(x * sx * Double(width)), cy = Int(y * sy * Double(height))
            for v in stride(from: cy - near, through: cy + near, by: near) where (0..<height).contains(v) {
                for u in stride(from: cx - near, through: cx + near, by: near) where (0..<width).contains(u) && pixels[v * width + u] > 90 { return true }
            }
            return false
        }
    }
}
