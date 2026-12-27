import AVFoundation
import CoreVideo
import Foundation
import VideoToolbox

/// HEVC `.mov` writer, with alpha unless `transparent` is off: premultiplied sRGB 32BGRA in, `kVTAlphaChannelMode_PremultipliedAlpha`,
/// Rec.709 primaries/transfer/matrix tags (values pass through unchanged, like the talent), no audio track.
///
/// A class (it owns AVAssetWriter state), isolated to the main actor like the WebKit capture that feeds it.
/// macOS encodes in software when the hardware encoder is taken: the same picture, but not the same bytes or ringing. `software` asks
/// for that one, for tests that compare two clips.
/// Back-pressure waits with `Task.sleep`, never a blocking wait. `cancel()` stops writing and deletes the file;
/// the renderer writes to a temporary name and moves it into place only after `finish()` succeeds.
@MainActor
final class AlphaVideoWriter {
    static let alphaMode = "kVTAlphaChannelMode_PremultipliedAlpha"
    /// Quality 0.9: at 0.75 HEVC ringing leaves text-edge fringes at 1080×1920 (spike gate c1).
    static let defaultQuality = 0.9

    let url: URL
    private let held: Held
    private var writer: AVAssetWriter { held.writer }
    var input: AVAssetWriterInput { held.input }
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor { held.adaptor }
    private let fps: Double
    private let width: Int
    private let height: Int

    init(url: URL, width: Int, height: Int, fps: Double, quality: Double = defaultQuality,
         transparent: Bool = true, software: Bool = false) throws(MotionError) {
        guard width > 0, height > 0, fps > 0 else { throw .writer("bad size \(width)x\(height) @ \(fps)") }
        try? FileManager.default.removeItem(at: url)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mov) } catch {
            throw .writer("cannot create \(url.lastPathComponent): \(error.localizedDescription)")
        }
        var compression: [String: Any] = [AVVideoQualityKey: quality, AVVideoExpectedSourceFrameRateKey: fps]
        if transparent {
            compression[kVTCompressionPropertyKey_AlphaChannelMode as String] = kVTAlphaChannelMode_PremultipliedAlpha
        }
        var settings: [String: Any] = [
            AVVideoCodecKey: transparent ? AVVideoCodecType.hevcWithAlpha : .hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ]
        if software {
            settings[AVVideoEncoderSpecificationKey] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]
        }
        // Never fall back to straight alpha: the frames are premultiplied, so a different mode would be wrong.
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw .unavailable("HEVC\(transparent ? " with premultiplied alpha" : "") is not supported for \(width)x\(height)")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ])
        guard writer.canAdd(input) else { throw .writer("cannot add the video input") }
        writer.add(input)
        guard writer.startWriting() else {
            throw .writer("startWriting: \(writer.error?.localizedDescription ?? "unknown")")
        }
        writer.startSession(atSourceTime: .zero)
        self.url = url; held = Held(writer: writer, input: input, adaptor: adaptor)
        self.fps = fps; self.width = width; self.height = height
    }

    /// A buffer from the adaptor's pool (or a fresh one), BGRA at the clip size.
    func makeBuffer() throws(MotionError) -> CVPixelBuffer {
        var out: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        }
        if out == nil {
            let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()]
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &out)
        }
        guard let out else { throw .writer("cannot allocate a pixel buffer") }
        return out
    }

    /// Appends frame `frame` at `frame / fps`. Waits (≤ 20 s, polling) while the encoder is busy.
    func append(_ buffer: CVPixelBuffer, frame: Int) async throws(MotionError) {
        var waited = 0
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw .writer(writer.error?.localizedDescription ?? "not writing") }
            guard waited < 20_000 else { throw .timeout(frame: frame) }
            if Task.isCancelled { throw .cancelled }
            try? await Task.sleep(for: .milliseconds(1))
            waited += 1
        }
        let time = CMTime(value: CMTimeValue(frame) * 1000, timescale: CMTimeScale((fps * 1000).rounded()))
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw .writer("append frame \(frame): \(writer.error?.localizedDescription ?? "unknown")")
        }
    }

    func finish() async throws(MotionError) {
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw .writer("finish: \(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")")
        }
    }

    /// Stops writing (if still writing) and deletes the file. `cancelWriting` waits for the system's encoder, which under load
    /// has been seen to never answer: the window must not wait with it.
    func cancel() {
        if writer.status == .writing {
            let open = held
            DispatchQueue.global(qos: .utility).async { open.writer.cancelWriting() }
        }
        // Open or not, the name is gone at once.
        try? FileManager.default.removeItem(at: url)
    }

    /// Letting go of a writer also waits for the system's encoder, a finished one too, and that has been seen to hang the main
    /// thread for good. Kept for a moment longer, so that the last reference is dropped in the background.
    deinit {
        let held = held
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { withExtendedLifetime(held) {} }
    }

    /// Used on the main actor until `cancel()` or `deinit` hands it over; nobody appends afterwards.
    private struct Held: @unchecked Sendable {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
    }
}
