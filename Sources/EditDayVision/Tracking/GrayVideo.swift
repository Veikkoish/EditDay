import AVFoundation
import EditDayCore
import Foundation

/// Reads a stretch of a video as small upright grey frames, with the times the file gives them.
struct GrayVideo: Sendable {
    let url: URL
    /// The longer side of the frames.
    var longSide = 640

    struct Info: Sendable {
        /// Upright size in the file's own pixels.
        let size: CGSize
        let range: ClosedRange<Double>
        let fps: Double
        let quarterTurns: Int
        /// Decoded size before turning.
        let decode: (width: Int, height: Int)
    }

    func info() async throws(VisionError) -> Info {
        do {
            guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else {
                throw VisionError.unreadable(path: url.path, message: "no video track")
            }
            let (t, natural, range, fps) = try await track.load(.preferredTransform, .naturalSize, .timeRange, .nominalFrameRate)
            let turns = Self.quarterTurns(t)
            let scale = min(1, Double(longSide) / max(natural.width, natural.height, 1))
            // Even sizes only: the picture is 4:2:0.
            func even(_ v: Double) -> Int { max(2, Int((v * scale / 2).rounded()) * 2) }
            let upright = turns % 2 == 0 ? natural : CGSize(width: natural.height, height: natural.width)
            return Info(size: upright, range: range.start.seconds...max(range.start.seconds, range.end.seconds),
                        fps: Double(fps) > 0 ? Double(fps) : 30, quarterTurns: turns, decode: (even(natural.width), even(natural.height)))
        } catch let error as VisionError { throw error } catch {
            throw .unreadable(path: url.path, message: error.localizedDescription)
        }
    }

    /// Clockwise quarter turns of a track transform. Cameras write no other angles.
    static func quarterTurns(_ t: CGAffineTransform) -> Int {
        let turn = Int((atan2(t.b, t.a) / (.pi / 2)).rounded())
        return ((turn % 4) + 4) % 4
    }

    /// Calls `body` with each frame of `range` in order until it returns false. Blocking work off the shared pool.
    func read(_ range: ClosedRange<Double>, info: Info, body: @escaping @Sendable (GrayFrame) -> Bool) async throws(VisionError) {
        let url = url, cancelled = CancelFlag()
        let failure: VisionError?? = await withTaskCancellationHandler {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
                return VisionError.unreadable(path: url.path, message: "no video track")
            }
            let box = TrackBox(asset: asset, track: track)
            // The queue's threads belong to no task, so only the flag tells them.
            return await BlockingIO.run { Self.decode(box, range, info: info) { !cancelled.isSet && body($0) } }
        } onCancel: { cancelled.set() }
        if Task.isCancelled { throw .failed(message: "cancelled") }
        if let error = failure ?? nil { throw error }
    }

    /// `AVAsset` and its tracks are only read, on one queue at a time.
    private struct TrackBox: @unchecked Sendable {
        let asset: AVURLAsset
        let track: AVAssetTrack
    }

    private static func decode(_ box: TrackBox, _ range: ClosedRange<Double>, info: Info, body: (GrayFrame) -> Bool) -> VisionError? {
        let path = box.asset.url.path
        guard let reader = try? AVAssetReader(asset: box.asset) else { return .unreadable(path: path, message: "cannot read") }
        let output = AVAssetReaderTrackOutput(track: box.track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: info.decode.width, kCVPixelBufferHeightKey as String: info.decode.height,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return .unreadable(path: path, message: "cannot decode") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, range.lowerBound), preferredTimescale: 30_000),
                                       end: CMTime(seconds: range.upperBound, preferredTimescale: 30_000))
        guard reader.startReading() else { return .unreadable(path: path, message: reader.error?.localizedDescription ?? "cannot read") }
        while true {
            let more = autoreleasepool { () -> Bool in
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return true }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard time >= range.lowerBound - 1e-4,
                      let frame = GrayFrame(time: time, buffer: buffer, quarterTurns: info.quarterTurns) else { return true }
                return body(frame)
            }
            if !more { break }
        }
        if reader.status == .failed { return .unreadable(path: path, message: reader.error?.localizedDescription ?? "read failed") }
        reader.cancelReading()
        return nil
    }

    /// All frames of a short stretch.
    func frames(_ range: ClosedRange<Double>, info: Info) async throws(VisionError) -> [GrayFrame] {
        let box = FrameBox()
        try await read(range, info: info) { box.add($0); return true }
        return box.frames
    }

    /// Filled by one decoding thread, read when it is done.
    private final class FrameBox: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [GrayFrame] = []
        func add(_ frame: GrayFrame) { lock.withLock { all.append(frame) } }
        var frames: [GrayFrame] { lock.withLock { all } }
    }
}
