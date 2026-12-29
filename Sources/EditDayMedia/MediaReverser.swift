import AVFoundation
import EditDayCore
import Foundation
import VideoToolbox

/// Writes a stretch of a video or recording backwards, picture and sound, at the original size and quality.
public enum MediaReverser {
    /// Reverses `range` of `source` (seconds) into a `.mov`. `progress` receives 0…1 as frames are written.
    public static func video(_ source: URL, range: ClosedRange<Double>, to destination: URL,
                             progress: (@Sendable (Double) -> Void)? = nil) async throws(MediaError) {
        let asset = AVURLAsset(url: source)
        let loaded: Loaded
        do {
            guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noTracks(path: source.path) }
            let audio: SoundReader?
            do { audio = try await SoundReader.open(source) } catch {
                // No sound track, or an empty one.
                guard case .noTracks = error else { throw error }
                audio = nil
            }
            let (size, transform, rate, formats) = try await video.load(.naturalSize, .preferredTransform, .estimatedDataRate, .formatDescriptions)
            let depth = formats.first.flatMap {
                CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int
            } ?? 8
            loaded = Loaded(asset: asset, video: video, audio: audio, size: size, transform: transform, rate: Double(rate),
                            tenBit: depth > 8)
        } catch let error as MediaError { throw error } catch {
            throw .unreadable(path: source.path, message: error.localizedDescription)
        }
        let input = BlockingTransfer(value: loaded)
        try await staged(destination) { (temp, flag) throws(MediaError) in
            try writeVideo(input.value, path: source.path, range: range, to: temp, flag: flag, progress: progress)
        }
    }

    /// Reverses `range` of a recording into a WAV exactly as long as `range`. Time outside `usable`, or outside the
    /// recording, is silent.
    public static func audio(_ source: URL, range: ClosedRange<Double>, usable: ClosedRange<Double>,
                             to destination: URL) async throws(MediaError) {
        let sound = try await SoundReader.open(source), channels = sound.channels
        try await staged(destination) { (temp, flag) throws(MediaError) in
            var samples = try reversedSamples(sound, range: range, flag: flag)
            let frames = samples.count / channels
            for i in 0..<frames where !usable.contains(range.upperBound - (Double(i) + 0.5) / rate) {
                for c in 0..<channels { samples[i * channels + c] = 0 }
            }
            do {
                guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: true),
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, frames))),
                      let out = buffer.floatChannelData?[0] else { throw MediaError.io(path: temp.path, message: "no audio buffer") }
                for i in samples.indices { out[i] = samples[i] }
                buffer.frameLength = AVAudioFrameCount(frames)
                let file = try AVAudioFile(forWriting: temp, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: true)
                try file.write(from: buffer)
            } catch let error as MediaError { throw error } catch {
                throw .io(path: temp.path, message: error.localizedDescription)
            }
        }
    }

    // MARK: - Internals

    private static let rate = SoundReader.rate
    /// Decoded frames held at once: half a second.
    private static let chunk = 0.5

    private struct Loaded {
        let asset: AVURLAsset, video: AVAssetTrack, audio: SoundReader?
        let size: CGSize, transform: CGAffineTransform
        let rate: Double, tenBit: Bool
    }

    /// Writes to a hidden neighbour first, so an interrupted run never leaves a half-made file in place.
    private static func staged(_ destination: URL,
                               _ body: @escaping @Sendable (URL, CancelFlag) throws(MediaError) -> Void) async throws(MediaError) {
        let fm = FileManager.default, folder = destination.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".\(UUID().uuidString).\(destination.pathExtension)")
        defer { try? fm.removeItem(at: temp) }
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            throw .io(path: folder.path, message: error.localizedDescription)
        }
        try await BlockingIO.run { (flag) throws(MediaError) in try body(temp, flag) }
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: temp, to: destination)
        } catch { throw .io(path: destination.path, message: error.localizedDescription) }
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 90_000) }

    private static func reader(_ asset: AVAsset, output: AVAssetReaderTrackOutput, from: Double, to: Double,
                               path: String) throws(MediaError) -> AVAssetReader {
        do {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: time(from), end: time(to))
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MediaError.unreadable(path: path, message: "cannot decode") }
            reader.add(output)
            guard reader.startReading() else {
                throw MediaError.unreadable(path: path, message: reader.error?.localizedDescription ?? "reader failed to start")
            }
            return reader
        } catch let error as MediaError { throw error } catch {
            throw .unreadable(path: path, message: error.localizedDescription)
        }
    }

    private static func reversedSamples(_ sound: SoundReader, range: ClosedRange<Double>, flag: CancelFlag) throws(MediaError) -> [Float] {
        let frames = Int(((range.upperBound - range.lowerBound) * rate).rounded()), channels = sound.channels
        // A little more on both sides: converting the rate is not exact at the very ends of what is read.
        let margin = 480
        let forwards = try sound.read(first: Int((range.lowerBound * rate).rounded()) - margin, frames: frames + 2 * margin, flag: flag)
        var samples = [Float](repeating: 0, count: frames * channels)
        for i in 0..<frames {
            for c in 0..<channels { samples[(frames - 1 - i) * channels + c] = forwards[(margin + i) * channels + c] }
        }
        return samples
    }

    private static func writeVideo(_ source: Loaded, path: String, range: ClosedRange<Double>, to url: URL,
                                   flag: CancelFlag, progress: (@Sendable (Double) -> Void)?) throws(MediaError) {
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mov) } catch { throw .io(path: url.path, message: error.localizedDescription) }
        var compression: [String: Any] = [AVVideoAverageBitRateKey: max(12_000_000, source.rate * 1.25)]
        if source.tenBit { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(source.size.width), AVVideoHeightKey: Int(source.size.height),
            AVVideoCompressionPropertiesKey: compression,
        ])
        video.transform = source.transform
        video.mediaTimeScale = 90_000
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        var sound: (input: AVAssetWriterInput, samples: [Float])?
        let channels = source.audio?.channels ?? 1
        if let audio = source.audio {
            let samples = try reversedSamples(audio, range: range, flag: flag)
            var settings = AudioPass.pcmSettings(channels: channels)
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            writer.add(input)
            sound = (input, samples)
        }
        func failure() -> MediaError { .io(path: url.path, message: writer.error?.localizedDescription ?? "could not write the reversed clip") }
        guard writer.startWriting() else { throw failure() }
        writer.startSession(atSourceTime: .zero)

        // The writer interleaves, so each input is fed whenever it is ready rather than one after the other.
        var fed = 0
        let slice = 4_800 * channels
        func feedSound() throws(MediaError) {
            while let (input, samples) = sound, fed < samples.count, input.isReadyForMoreMediaData {
                let part = Array(samples[fed..<min(samples.count, fed + slice)])
                guard let buffer = pcmBuffer(part, channels: channels, at: fed / channels), input.append(buffer) else { throw failure() }
                fed += part.count
            }
            if let sound, fed >= sound.samples.count, fed != .max { sound.input.markAsFinished(); fed = .max }
        }
        let format = source.tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var high = range.upperBound, written = 0, last = CMTime(value: -1, timescale: 90_000)
        while high > range.lowerBound + 1e-6 {
            let low = max(range.lowerBound, high - chunk)
            let output = AVAssetReaderTrackOutput(track: source.video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
            let reader = try reader(source.asset, output: output, from: low, to: high, path: path)
            var frames: [(start: Double, pixels: CVPixelBuffer)] = []
            while let buffer = output.copyNextSampleBuffer() {
                if flag.isCancelled { reader.cancelReading(); writer.abandon(); throw .io(path: path, message: "cancelled") }
                let start = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                // A frame that began in the previous chunk is written with that chunk.
                guard start >= low - 1e-4 || low <= range.lowerBound, start < high - 1e-4,
                      let pixels = CMSampleBufferGetImageBuffer(buffer) else { continue }
                frames.append((start, pixels))
            }
            if reader.status == .failed { throw .unreadable(path: path, message: reader.error?.localizedDescription ?? "video decode failed") }
            frames.sort { $0.start < $1.start }
            for i in frames.indices.reversed() {
                // On screen until the next frame starts; that moment is where it begins when played backwards.
                let until = i + 1 < frames.count ? frames[i + 1].start : high
                var at = time(range.upperBound - until)
                if at <= last { at = CMTime(value: last.value + 1, timescale: 90_000) }
                while !video.isReadyForMoreMediaData {
                    if flag.isCancelled { writer.abandon(); throw .io(path: path, message: "cancelled") }
                    guard writer.status == .writing else { throw failure() }
                    try feedSound()
                    usleep(1_000)
                }
                guard adaptor.append(frames[i].pixels, withPresentationTime: at) else { throw failure() }
                last = at
                written += 1
                progress?(min(1, at.seconds / (range.upperBound - range.lowerBound)))
                try feedSound()
            }
            high = low
        }
        guard written > 0 else { writer.abandon(); throw .unreadable(path: path, message: "no frames to reverse") }
        video.markAsFinished()
        while sound != nil, fed != .max {
            guard writer.status == .writing, !flag.isCancelled else { throw failure() }
            try feedSound()
            usleep(1_000)
        }
        writer.endSession(atSourceTime: time(range.upperBound - range.lowerBound))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw failure() }
    }

    private static func pcmBuffer(_ samples: [Float], channels: Int, at frame: Int) -> CMSampleBuffer? {
        let bytes = samples.count * MemoryLayout<Float>.size, frames = samples.count / channels
        var info = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?, block: CMBlockBuffer?, result: CMSampleBuffer?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &info, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                             magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr, let format,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              samples.withUnsafeBytes({ raw in
                  raw.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) } ?? -1
              }) == noErr,
              CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
                presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(rate)),
                packetDescriptions: nil, sampleBufferOut: &result) == noErr else { return nil }
        return result
    }
}
