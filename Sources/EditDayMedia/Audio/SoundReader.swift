import AVFoundation
import Foundation

/// The first audio track of a media file, decoded to 48 kHz interleaved Float on request. Times are the file's own
/// seconds. Reading is blocking: call it inside `BlockingIO`.
struct SoundReader: Sendable {
    static let rate = 48_000.0

    let path: String
    let channels: Int
    /// End of the audio in the file's own time.
    let duration: Double
    private let input: BlockingTransfer<(asset: AVURLAsset, track: AVAssetTrack)>

    /// Throws `.noTracks` when the file has no sound.
    static func open(_ url: URL) async throws(MediaError) -> SoundReader {
        let asset = AVURLAsset(url: url)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw MediaError.noTracks(path: url.path)
            }
            let (range, formats) = try await track.load(.timeRange, .formatDescriptions)
            let info = formats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            guard range.end.seconds.isFinite, range.duration.seconds > 0 else { throw MediaError.noTracks(path: url.path) }
            return SoundReader(path: url.path, channels: min(2, max(1, Int(info?.mChannelsPerFrame ?? 1))),
                               duration: range.end.seconds, input: BlockingTransfer(value: (asset, track)))
        } catch let error as MediaError { throw error } catch {
            throw .unreadable(path: url.path, message: error.localizedDescription)
        }
    }

    /// `frames` frames from `first` (may be negative or run past the end: those frames are silent).
    func read(first: Int, frames: Int, flag: CancelFlag) throws(MediaError) -> [Float] {
        var samples = [Float](repeating: 0, count: max(0, frames) * channels)
        try stream(first: first, frames: frames, flag: flag) { part, at in
            let skip = max(0, first - at)
            let count = min(part.count / channels - skip, first + frames - at - skip)
            guard count > 0 else { return }
            let to = (at + skip - first) * channels
            samples.replaceSubrange(to..<to + count * channels, with: part[skip * channels..<(skip + count) * channels])
        }
        return samples
    }

    /// Hands decoded chunks and the file frame each one starts at to `body`, in order.
    func stream(first: Int, frames: Int, flag: CancelFlag, _ body: ([Float], Int) -> Void) throws(MediaError) {
        let from = Double(max(0, first)) / Self.rate, to = min(duration, Double(first + frames) / Self.rate)
        guard to > from else { return }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: input.value.asset) } catch {
            throw .unreadable(path: path, message: error.localizedDescription)
        }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 48_000),
                                       end: CMTime(seconds: to, preferredTimescale: 48_000))
        let output = AVAssetReaderTrackOutput(track: input.value.track, outputSettings: AudioPass.pcmSettings(channels: channels))
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw .unreadable(path: path, message: "cannot decode the audio track") }
        reader.add(output)
        guard reader.startReading() else {
            throw .unreadable(path: path, message: reader.error?.localizedDescription ?? "audio reader failed to start")
        }
        while let buffer = output.copyNextSampleBuffer() {
            if flag.isCancelled { reader.cancelReading(); throw .io(path: path, message: "cancelled") }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            var part = [Float](repeating: 0, count: count)
            let status = part.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count, destination: base)
            }
            guard status == noErr else { throw .unreadable(path: path, message: "CMBlockBuffer copy failed (\(status))") }
            body(part, Int((CMSampleBufferGetPresentationTimeStamp(buffer).seconds * Self.rate).rounded()))
        }
        if reader.status == .failed {
            throw .unreadable(path: path, message: reader.error?.localizedDescription ?? "audio decode failed")
        }
    }
}
