import AVFoundation
import Foundation

/// Extracts the first audio track of a media file to a 16 kHz mono 16-bit PCM WAV (the speech engines' input).
public struct AudioExtractor: Sendable {
    public static let sampleRate = 16_000
    static let bytesPerSample = 2
    static let headerSize = 44
    private static let bytesPerSecond = Double(sampleRate * bytesPerSample)
    /// Resampled chunks can be stamped this far (s) off their place in the stream.
    private static let longestJitter = 0.01

    /// Writes `to` (16 kHz mono s16le WAV) from the audio track of `from` and returns the time its audio ends, in seconds.
    /// If `to` already exists and is newer than `from`, nothing is extracted and its duration is returned.
    @discardableResult
    public static func extract(from source: URL, to destination: URL) async throws(MediaError) -> Double {
        if let cached = cachedDuration(source: source, destination: destination), await !lacksLead(cached, source: source) { return cached }

        let path = source.path
        let asset = AVURLAsset(url: source)
        let track: AVAssetTrack
        do {
            guard let first = try await asset.loadTracks(withMediaType: .audio).first else {
                throw MediaError.noSound(path: path)
            }
            track = first
        } catch let error as MediaError {
            throw error
        } catch {
            throw MediaError.unreadable(path: path, message: error.localizedDescription)
        }

        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).part")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw MediaError.io(path: dir.path, message: error.localizedDescription)
        }
        defer { try? fm.removeItem(at: temp) }

        let input = BlockingTransfer(value: (asset: asset, track: track))
        let dataBytes = try await BlockingIO.run { (flag) throws(MediaError) -> Int in
            try readPCM(asset: input.value.asset, track: input.value.track, sourcePath: path, into: temp, flag: flag)
        }
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: temp, to: destination)
        } catch {
            throw MediaError.io(path: destination.path, message: error.localizedDescription)
        }
        return Double(dataBytes) / Double(sampleRate * bytesPerSample)
    }

    /// Whether a WAV this long is one from before the silence ahead of late-starting sound was kept: its words would all be early.
    private static func lacksLead(_ duration: Double, source: URL) async -> Bool {
        guard let track = try? await AVURLAsset(url: source).loadTracks(withMediaType: .audio).first,
              let (range, segments) = try? await track.load(.timeRange, .segments),
              let start = segments.first(where: { !$0.isEmpty })?.timeMapping.target.start.seconds, start > 0.04 else { return false }
        return abs(duration - (range.end.seconds - start)) < abs(duration - range.end.seconds)
    }

    /// Duration of an existing extracted WAV if it is newer than the source, else nil.
    static func cachedDuration(source: URL, destination: URL) -> Double? {
        let fm = FileManager.default
        guard let dAttr = try? fm.attributesOfItem(atPath: destination.path),
              let sAttr = try? fm.attributesOfItem(atPath: source.path),
              let dDate = dAttr[.modificationDate] as? Date,
              let sDate = sAttr[.modificationDate] as? Date,
              let size = dAttr[.size] as? Int,
              dDate > sDate, size >= headerSize
        else { return nil }
        guard let file = try? AVAudioFile(forReading: destination),
              file.fileFormat.sampleRate == Double(sampleRate), file.fileFormat.channelCount == 1
        else { return nil }
        return Double(file.length) / Double(sampleRate)
    }

    /// Streams resampled PCM into `url` (header + data) and returns the number of data bytes. Blocking: runs on the
    /// `BlockingIO` queue.
    private static func readPCM(asset: AVURLAsset, track: AVAssetTrack, sourcePath: String, into url: URL,
                                flag: CancelFlag) throws(MediaError) -> Int
    {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw MediaError.unreadable(path: sourcePath, message: error.localizedDescription)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw MediaError.unreadable(path: sourcePath, message: "cannot decode audio track to 16 kHz PCM")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw MediaError.unreadable(
                path: sourcePath, message: reader.error?.localizedDescription ?? "audio reader failed to start")
        }

        guard FileManager.default.createFile(atPath: url.path, contents: wavHeader(dataBytes: 0)),
              let handle = try? FileHandle(forWritingTo: url)
        else { throw MediaError.io(path: url.path, message: "cannot create file") }
        defer { try? handle.close() }

        var total = 0
        do {
            try handle.seekToEnd()
            while let buffer = output.copyNextSampleBuffer() {
                if flag.isCancelled {
                    reader.cancelReading()
                    throw MediaError.io(path: url.path, message: "cancelled")
                }
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                guard length > 0 else { continue }
                var chunk = Data(count: length)
                let status = chunk.withUnsafeMutableBytes { raw -> OSStatus in
                    guard let base = raw.baseAddress else { return -1 }
                    return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
                }
                guard status == noErr else {
                    throw MediaError.unreadable(path: sourcePath, message: "CMBlockBuffer copy failed (\(status))")
                }
                // Sound that starts after the picture, or stops for a while, keeps its place: the words are timed from this file.
                let start = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                if start.isFinite, start < 86_400, start - Double(total) / bytesPerSecond > longestJitter {
                    total = Int((start * Double(sampleRate)).rounded()) * bytesPerSample
                    try handle.seek(toOffset: UInt64(headerSize + total))  // the part skipped reads as silence
                }
                try handle.write(contentsOf: chunk)
                total += length
            }
            if reader.status == .failed {
                throw MediaError.unreadable(
                    path: sourcePath, message: reader.error?.localizedDescription ?? "audio decode failed")
            }
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: wavHeader(dataBytes: total))
        } catch let error as MediaError {
            throw error
        } catch {
            throw MediaError.io(path: url.path, message: error.localizedDescription)
        }
        return total
    }

    /// Canonical 44-byte RIFF/WAVE header for 16 kHz mono s16le.
    static func wavHeader(dataBytes: Int) -> Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(truncatingIfNeeded: v).littleEndian) { d.append(contentsOf: $0) } }
        let byteRate = sampleRate * bytesPerSample
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(sampleRate); u32(byteRate); u16(bytesPerSample); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        return d
    }
}
