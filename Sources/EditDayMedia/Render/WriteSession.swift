import AVFoundation
import Foundation
import Synchronization
import VideoToolbox

/// Pass 2 of the export: pulls composed frames from AVAssetReaderVideoCompositionOutput and mastered PCM from
/// memory, and feeds both into one AVAssetWriter.
///
/// `@unchecked Sendable` justification: the AVFoundation reader/writer objects are not Sendable, but they are used
/// exactly as AVFoundation documents for concurrent feeding: each writer input is driven only from its own serial
/// queue via `requestMediaDataWhenReady(on:)`, and the per-input cursors (`audioCursor`, `videoDone`/`audioDone`)
/// are touched only on that same queue. Setup and `finishWriting` happen strictly before/after the pumps run
/// (ordered by the DispatchGroup). Cancellation only sets the atomic `cancelled` flag and schedules a finish step on
/// each input's own queue, so `cancelReading`/`markAsFinished` never race an in-flight `append`; `cancelWriting`
/// runs in `run()` after both pumps have finished.
final class WriteSession: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let videoOutput: AVAssetReaderVideoCompositionOutput
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let audioFormat: CMAudioFormatDescription?
    private let audio: AudioPass.Mastered?
    private let duration: CMTime
    private let url: URL
    private let progress: (@Sendable (Double) -> Void)?
    private let videoQueue = DispatchQueue(label: "editday.export.video", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "editday.export.audio", qos: .userInitiated)
    /// One `enter` per active input; left exactly once per input (guarded by the queue-confined done flags).
    private let group = DispatchGroup()
    private let cancelled = Atomic<Bool>(false)

    // Queue-confined state (see the type comment).
    private var videoDone = false
    private var audioDone = false
    private var audioCursor = 0
    private var lastProgress = -1.0

    static let audioChunkFrames = 4_096

    init(built: BuiltComposition, url: URL, preset: RenderPreset, fps: Double, audio: AudioPass.Mastered?,
         progress: (@Sendable (Double) -> Void)?) throws(RenderError) {
        self.url = url
        self.audio = audio
        self.duration = built.duration
        self.progress = progress
        do {
            reader = try AVAssetReader(asset: built.composition)
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        } catch {
            throw .writer(path: url.path, message: error.localizedDescription)
        }
        writer.shouldOptimizeForNetworkUse = true
        reader.timeRange = CMTimeRange(start: .zero, duration: built.duration)

        videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: built.videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ])
        videoOutput.videoComposition = built.videoComposition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw .reader("cannot add video composition output") }
        reader.add(videoOutput)

        let settings = Self.videoSettings(size: built.renderSize, preset: preset, fps: fps)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw .writer(path: url.path, message: "video settings rejected: \(preset.codec.rawValue) \(built.renderSize)")
        }
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw .writer(path: url.path, message: "cannot add video input") }
        writer.add(videoInput)

        if let audio {
            let format = try Self.pcmFormat(channels: audio.channels)
            let aac = try Self.aacSettings(channels: audio.channels, writer: writer, path: url.path)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aac, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw .writer(path: url.path, message: "cannot add audio input") }
            writer.add(input)
            audioInput = input
            audioFormat = format
        } else {
            audioInput = nil
            audioFormat = nil
        }
    }

    static func videoSettings(size: CGSize, preset: RenderPreset, fps: Double) -> [String: Any] {
        [
            AVVideoCodecKey: preset.codec,
            AVVideoWidthKey: Int(size.width.rounded()),
            AVVideoHeightKey: Int(size.height.rounded()),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: preset.bitsPerSecond,
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                AVVideoMaxKeyFrameIntervalKey: Int((fps * 2).rounded()),
            ] as [String: Any],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoEncoderSpecificationKey: [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true,
            ],
        ]
    }

    private static func aacSettings(channels: Int, writer: AVAssetWriter, path: String) throws(RenderError)
        -> [String: Any]
    {
        for bitrate in [192_000, 160_000, 128_000] {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioPass.sampleRate,
                AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitrate,
            ]
            if writer.canApply(outputSettings: settings, forMediaType: .audio) { return settings }
        }
        throw .writer(path: path, message: "AAC \(channels) ch settings rejected")
    }

    private static func pcmFormat(channels: Int) throws(RenderError) -> CMAudioFormatDescription {
        let bytes = UInt32(MemoryLayout<Float>.size * channels)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: AudioPass.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: bytes,
            mFramesPerPacket: 1, mBytesPerFrame: bytes, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32,
            mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
            magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else { throw .writer(path: "", message: "PCM format (\(status))") }
        return format
    }

    func run() async throws(RenderError) {
        if Task.isCancelled { throw .cancelled }
        guard reader.startReading() else {
            throw .reader("video read failed to start: \(reader.error?.localizedDescription ?? "?")")
        }
        if Task.isCancelled { reader.cancelReading(); throw .cancelled }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw .writer(path: url.path, message: writer.error?.localizedDescription ?? "writer failed to start")
        }
        writer.startSession(atSourceTime: .zero)
        // Enter before the cancellation handler can run, so its leaves are always balanced.
        group.enter()
        if audioInput != nil { group.enter() }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                videoInput.requestMediaDataWhenReady(on: videoQueue) { [self] in
                    if pumpVideo() { group.leave() }
                }
                if let audioInput {
                    audioInput.requestMediaDataWhenReady(on: audioQueue) { [self] in
                        if pumpAudio() { group.leave() }
                    }
                }
                group.notify(queue: videoQueue) { done.resume() }
            }
        } onCancel: {
            self.cancelled.store(true, ordering: .releasing)
            // The inputs may never call the request blocks again: finish each one on its own queue (serialized
            // with its pump, so no append is in flight).
            self.videoQueue.async { if self.cancelVideo() { self.group.leave() } }
            if self.audioInput != nil {
                self.audioQueue.async { if self.cancelAudio() { self.group.leave() } }
            }
        }

        if cancelled.load(ordering: .acquiring) || Task.isCancelled {
            // Both pumps are done (group notified), so nothing is appending any more.
            reader.cancelReading()
            writer.cancelWriting()
            throw .cancelled
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw .reader("video composition failed: \(reader.error?.localizedDescription ?? "?")")
        }
        if writer.status == .failed {
            throw .writer(path: url.path, message: writer.error?.localizedDescription ?? "append failed")
        }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw .writer(path: url.path, message: writer.error?.localizedDescription ?? "finish failed")
        }
    }

    /// Runs on `videoQueue`. Returns true exactly once, when the video input is finished.
    private func pumpVideo() -> Bool {
        guard !videoDone else { return false }
        while videoInput.isReadyForMoreMediaData {
            if cancelled.load(ordering: .acquiring) { return cancelVideo() }
            guard reader.status == .reading, let buffer = videoOutput.copyNextSampleBuffer() else {
                return finishVideo()
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            guard videoInput.append(buffer) else { return finishVideo() }
            report(pts)
        }
        return false
    }

    /// On `videoQueue`: stops decoding and finishes the input. Returns true if this call finished it.
    private func cancelVideo() -> Bool {
        guard !videoDone else { return false }
        reader.cancelReading()
        return finishVideo()
    }

    private func finishVideo() -> Bool {
        videoInput.markAsFinished()
        videoDone = true
        return true
    }

    private func report(_ pts: CMTime) {
        guard let progress, duration.seconds > 0 else { return }
        let fraction = min(max(pts.seconds / duration.seconds, 0), 1) * 0.98
        if fraction - lastProgress >= 0.01 {
            lastProgress = fraction
            progress(fraction)
        }
    }

    /// Runs on `audioQueue`. Returns true exactly once, when the audio input is finished.
    private func pumpAudio() -> Bool {
        guard !audioDone, let audioInput, let audio, let audioFormat else { return false }
        let channels = audio.channels
        let totalFrames = audio.samples.count / channels
        while audioInput.isReadyForMoreMediaData {
            if cancelled.load(ordering: .acquiring) { return finishAudio(audioInput) }
            guard audioCursor < totalFrames, writer.status == .writing else { return finishAudio(audioInput) }
            let frames = min(Self.audioChunkFrames, totalFrames - audioCursor)
            guard let buffer = Self.sampleBuffer(audio.samples, frameOffset: audioCursor, frames: frames,
                                                 channels: channels, format: audioFormat),
                  audioInput.append(buffer)
            else { return finishAudio(audioInput) }
            audioCursor += frames
        }
        return false
    }

    /// On `audioQueue`: finishes the audio input if a pump hasn't. Returns true if this call finished it.
    private func cancelAudio() -> Bool {
        guard !audioDone, let audioInput else { return false }
        return finishAudio(audioInput)
    }

    private func finishAudio(_ input: AVAssetWriterInput) -> Bool {
        input.markAsFinished()
        audioDone = true
        return true
    }

    /// Interleaved Float32 chunk → CMSampleBuffer with PTS = frame offset at 48 kHz.
    static func sampleBuffer(_ samples: [Float], frameOffset: Int, frames: Int, channels: Int,
                             format: CMAudioFormatDescription) -> CMSampleBuffer? {
        let byteCount = frames * channels * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block
        else { return nil }
        let status = samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base + frameOffset * channels * MemoryLayout<Float>.size, blockBuffer: block,
                offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard status == noErr else { return nil }
        var buffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(frameOffset), timescale: CMTimeScale(AudioPass.sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &buffer) == noErr
        else { return nil }
        return buffer
    }
}
