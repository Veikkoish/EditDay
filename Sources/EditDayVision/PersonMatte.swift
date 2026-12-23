import AVFoundation
import CoreImage
import Foundation
import Synchronization
import Vision

/// Vision person-segmentation quality. `balanced` and `accurate` measured order-independent on SIM (stateful vs fresh
/// requests, sequential/reversed/random order, jump cuts: identical bytes); `fast` really is stateful (ADR 0019).
public enum MatteLevel: String, Sendable, CaseIterable, Codable {
    case fast, balanced, accurate

    var vision: VNGeneratePersonSegmentationRequest.QualityLevel {
        switch self {
        case .fast: .fast
        case .balanced: .balanced
        case .accurate: .accurate
        }
    }
}

public struct MatteReport: Sendable, Equatable {
    public var frames: Int
    public var wallSeconds: Double
    public var bytes: Int
    /// Size of the mask Vision returned (upright), before it was resampled to the source frame.
    public var maskWidth: Int
    public var maskHeight: Int
    /// The largest share of a sampled frame that is a person, 0–1.
    public var largestCoverage: Double
    /// Nobody is in the picture, so a cutout would show only its background.
    public var isEmpty: Bool { largestCoverage < 0.003 }
}

/// Produces a person matte for a whole source: a muted video file in the source's own geometry (same coded size,
/// same `preferredTransform`, same sample times), whose gray value is the person coverage (white = person). The
/// compositor puts it through the identical `fill` as the A frame, so the two line up pixel for pixel.
public enum PersonMatte {
    /// Upright mask (any size; it covers the whole upright frame, stretched) for `frame`, which is in buffer
    /// geometry (padding removed) and is shown upright with `orientation`. Gray/red = coverage. Nil = empty mask.
    public typealias MaskFunction = @Sendable (_ frame: CIImage, _ orientation: CGImagePropertyOrientation) -> CIImage?

    /// Writes the matte of `source` to `output` (atomically: a hidden partial file is moved into place).
    /// Blocking decode/Vision/encode run on `BlockingIO`'s queue, never the cooperative pool. Cancellable between frames.
    public static func generate(source: URL, to output: URL, level: MatteLevel = .accurate, mask: MaskFunction? = nil,
                                progress: (@Sendable (Double) -> Void)? = nil) async throws(VisionError) -> MatteReport {
        let asset = AVURLAsset(url: source)
        let track: AVAssetTrack
        let transform: CGAffineTransform, natural: CGSize, range: CMTimeRange
        do {
            guard let t = try await asset.loadTracks(withMediaType: .video).first else {
                throw VisionError.unreadable(path: source.path, message: "no video track")
            }
            track = t
            (transform, natural, range) = try await t.load(.preferredTransform, .naturalSize, .timeRange)
        } catch let error as VisionError {
            throw error
        } catch {
            throw .unreadable(path: source.path, message: error.localizedDescription)
        }
        let job = MatteJob(asset: asset, track: track, transform: transform, natural: natural, range: range,
                           output: output, level: level, mask: mask, progress: progress)
        let cancelled = CancelFlag()
        let result = await withTaskCancellationHandler {
            await BlockingIO.run { job.run(cancelled: cancelled) }
        } onCancel: {
            cancelled.set()
        }
        return try result.get()
    }

    /// The EXIF orientation that shows a buffer upright for a track `preferredTransform` (rotations only).
    public static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }
        if near(t.a, 0), near(t.b, 1), near(t.c, -1), near(t.d, 0) { return .right }
        if near(t.a, 0), near(t.b, -1), near(t.c, 1), near(t.d, 0) { return .left }
        if near(t.a, -1), near(t.b, 0), near(t.c, 0), near(t.d, -1) { return .down }
        return .up
    }

    /// The upright `mask` (stretched over the upright frame) resampled into buffer geometry `natural`: the inverse
    /// of the compositor's upright step (preferredTransform conjugated into CI space), so `fill` undoes it exactly.
    static func toBufferGeometry(_ mask: CIImage, transform t: CGAffineTransform, natural: CGSize) -> CIImage {
        let upright = CGAffineTransform(a: t.a, b: -t.b, c: -t.c, d: t.d, tx: 0, ty: 0)
        let size = CGRect(origin: .zero, size: natural).applying(upright).size
        let m = mask.transformed(by: CGAffineTransform(translationX: -mask.extent.minX, y: -mask.extent.minY))
        guard m.extent.width > 0, m.extent.height > 0 else { return CIImage(color: .black) }
        var image = m.transformed(by: CGAffineTransform(scaleX: size.width / m.extent.width,
                                                        y: size.height / m.extent.height))
        image = image.transformed(by: upright.inverted())
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        return image.cropped(to: CGRect(origin: .zero, size: natural))
    }
}

/// One cancellation flag shared with the blocking loop.
final class CancelFlag: Sendable {
    private let value = Mutex(false)
    func set() { value.withLock { $0 = true } }
    var isSet: Bool { value.withLock { $0 } }
}
