import AVFoundation
import CoreImage
import Foundation
import Metal
import Vision

/// The blocking decode → mask → encode loop of `PersonMatte.generate`. Runs on `BlockingIO`'s queue only.
/// `@unchecked Sendable` only for `AVAssetTrack` (not Sendable in the SDK): the job is built on the caller, handed to
/// exactly one blocking body, and never shared after.
struct MatteJob: @unchecked Sendable {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let transform: CGAffineTransform
    let natural: CGSize
    let range: CMTimeRange
    let output: URL
    let level: MatteLevel
    let mask: PersonMatte.MaskFunction?
    let progress: (@Sendable (Double) -> Void)?

    /// Pass-through color (as the compositor): gray values are written as-is.
    static let context: CIContext = {
        let options: [CIContextOption: Any] = [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
                                               .cacheIntermediates: false]
        if let device = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()

    func run(cancelled: CancelFlag) -> Result<MatteReport, VisionError> {
        let started = Date()
        let fm = FileManager.default
        let partial = output.deletingLastPathComponent()
            .appendingPathComponent(".\(output.deletingPathExtension().lastPathComponent).partial-\(UUID().uuidString).mov")
        do {
            try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failure(.failed(message: "cannot create \(output.deletingLastPathComponent().lastPathComponent): \(error.localizedDescription)"))
        }
        defer { try? fm.removeItem(at: partial) }
        let width = Int(natural.width.rounded()), height = Int(natural.height.rounded())
        guard width > 0, height > 0 else { return .failure(.failed(message: "bad video size \(natural)")) }

        let reader: AVAssetReader
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        readerOutput.alwaysCopiesSampleData = false
        do { reader = try AVAssetReader(asset: asset) } catch {
            return .failure(.unreadable(path: asset.url.path, message: error.localizedDescription))
        }
        guard reader.canAdd(readerOutput) else { return .failure(.failed(message: "cannot read the video track")) }
        reader.add(readerOutput)

        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: partial, fileType: .mov) } catch {
            return .failure(.failed(message: "cannot write matte: \(error.localizedDescription)"))
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: Self.settings(width: width, height: height))
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ])
        guard writer.canAdd(input) else { return .failure(.failed(message: "cannot add matte video input")) }
        writer.add(input)
        guard reader.startReading() else {
            return .failure(.unreadable(path: asset.url.path, message: reader.error?.localizedDescription ?? "cannot start reading"))
        }
        guard writer.startWriting() else {
            return .failure(.failed(message: "matte writer: \(writer.error?.localizedDescription ?? "cannot start")"))
        }
        writer.startSession(atSourceTime: range.start)

        let orientation = PersonMatte.orientation(for: transform)
        var frames = 0, maskSize = (0, 0), coverage = 0.0
        var end = range.start
        let total = max(range.duration.seconds, 0.001)
        while let sample = readerOutput.copyNextSampleBuffer() {
            if cancelled.isSet {
                reader.cancelReading(); writer.abandon()
                return .failure(.failed(message: "matte cancelled"))
            }
            guard let frame = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let duration = CMSampleBufferGetDuration(sample)
            let upright: CIImage?
            switch personMask(frame, orientation: orientation) {
            case .success(let m): upright = m
            case .failure(let e): reader.cancelReading(); writer.abandon(); return .failure(e)
            }
            if let upright {
                maskSize = (Int(upright.extent.width), Int(upright.extent.height))
                if frames % Self.coverageStep == 0 { coverage = max(coverage, Self.coverage(upright)) }
            }
            let gray = Self.gray(upright.map { PersonMatte.toBufferGeometry($0, transform: transform, natural: natural) },
                                 width: width, height: height)
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed || cancelled.isSet { break }
                usleep(1000)
            }
            if cancelled.isSet {
                reader.cancelReading(); writer.abandon()
                return .failure(.failed(message: "matte cancelled"))
            }
            guard let pool = adaptor.pixelBufferPool else {
                reader.cancelReading(); writer.abandon()
                return .failure(.failed(message: "matte writer: \(writer.error?.localizedDescription ?? "no buffer pool")"))
            }
            var out: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
            guard let out else { reader.cancelReading(); writer.abandon(); return .failure(.failed(message: "no matte buffer")) }
            Self.context.render(gray, to: out, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: nil)
            guard adaptor.append(out, withPresentationTime: pts) else {
                reader.cancelReading()
                return .failure(.failed(message: "matte writer: \(writer.error?.localizedDescription ?? "append failed")"))
            }
            frames += 1
            end = duration.isValid && duration > .zero ? pts + duration : pts
            progress?(min(max((pts - range.start).seconds / total, 0), 1))
        }
        guard reader.status == .completed else {
            writer.abandon()
            return .failure(.unreadable(path: asset.url.path, message: reader.error?.localizedDescription ?? "read failed"))
        }
        guard frames > 0 else { writer.abandon(); return .failure(.failed(message: "source has no frames")) }
        input.markAsFinished()
        // The source track's end, so the last frame lasts as long as A's (a reader's last sample often has no duration).
        writer.endSession(atSourceTime: max(end, range.end))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            return .failure(.failed(message: "matte writer: \(writer.error?.localizedDescription ?? "did not finish")"))
        }
        do {
            if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
            try fm.moveItem(at: partial, to: output)
        } catch {
            return .failure(.failed(message: "cannot move matte into place: \(error.localizedDescription)"))
        }
        let bytes = ((try? fm.attributesOfItem(atPath: output.path))?[.size] as? Int) ?? 0
        return .success(MatteReport(frames: frames, wallSeconds: Date().timeIntervalSince(started), bytes: bytes,
                                    maskWidth: maskSize.0, maskHeight: maskSize.1, largestCoverage: coverage))
    }

    /// The upright mask of one decoded frame: the injected function, else Vision person segmentation at `level`.
    private func personMask(_ frame: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> Result<CIImage?, VisionError> {
        var image = CIImage(cvPixelBuffer: frame)
        let extent = image.extent
        let padded = extent.width > natural.width + 0.5 || extent.height > natural.height + 0.5
        if padded {
            // Same padding rule as the compositor: keep the top `natural` rows (CI y is bottom-up).
            image = image.cropped(to: CGRect(x: extent.minX, y: extent.maxY - natural.height,
                                             width: natural.width, height: natural.height))
        }
        if let mask { return .success(mask(image, orientation)) }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = level.vision
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = padded ? VNImageRequestHandler(ciImage: image, orientation: orientation, options: [:])
            : VNImageRequestHandler(cvPixelBuffer: frame, orientation: orientation, options: [:])
        do { try handler.perform([request]) } catch {
            return .failure(.failed(message: "person segmentation: \(error.localizedDescription)"))
        }
        guard let buffer = request.results?.first?.pixelBuffer else { return .success(nil) }
        return .success(CIImage(cvPixelBuffer: buffer))
    }

    static let coverageStep = 10

    /// Mean of the mask, 0–1.
    static func coverage(_ mask: CIImage) -> Double {
        let mean = mask.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: mask.extent)])
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(mean, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return Double(pixel[0]) / 255
    }

    /// Coverage as opaque gray (R = G = B = coverage, A = 1) on the buffer canvas; black where there is no mask.
    static func gray(_ mask: CIImage?, width: Int, height: Int) -> CIImage {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: rect)
        guard let mask else { return black }
        let r = CIVector(x: 1, y: 0, z: 0, w: 0)
        let spread = mask.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": r, "inputGVector": r, "inputBVector": r,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        return spread.cropped(to: rect).composited(over: black)
    }

    /// HEVC where the encoder takes the size, H.264 otherwise (tiny test fixtures). Rec.709 tags like the sources.
    static func settings(width: Int, height: Int) -> [String: Any] {
        let color: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        let hevc = width >= 64 && height >= 64
        let bitrate = max(width * height * 2, 200_000)  // ~4 Mbit/s at 1920×1080; masks are mostly flat
        return [
            AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoColorPropertiesKey: color,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate],
        ]
    }
}
