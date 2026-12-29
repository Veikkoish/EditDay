import AVFoundation
import Accelerate
import CryptoKit
import EditDayCore
import Foundation

/// The sound of a clip whose speed changes, as a file of its own that plays as recorded: the same pitch, no gaps, and never more than
/// about 20 ms away from its picture, less than a frame. Made once per clip and kept in the temporary folder.
///
/// Short overlapping pieces are taken from where the picture is and moved by a few milliseconds to where they fit the piece before
/// (WSOLA). Where the speed is 1 the pieces follow each other and the sound is a copy.
enum RampSound {
    /// Seconds a piece moves on, and how far it may be moved to fit.
    static let hop = 0.02, reach = 0.01
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("editday-ramp-sound", isDirectory: true)

    /// The sound from source second `from` to `to`. The file itself starts at source second `offset`.
    static func file(of asset: AVURLAsset, pace: Pace, from: Double, to: Double, offset: Double = 0) async throws(RenderError) -> AVURLAsset {
        let values = try? asset.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        // An enhanced voice is named after what is in it, and its date is that of its last use.
        let named = asset.url.deletingLastPathComponent().lastPathComponent == VoiceSound.folder.lastPathComponent
        let changed = named ? 0 : values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "2|\(asset.url.path)|\(values?.fileSize ?? 0)|\(changed)|\(from)|\(to)|\(offset)|\(pace.speed)|"
            + (pace.ramp?.points ?? []).map { "\($0.time):\($0.speed)" }.joined(separator: ",")
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let url = folder.appendingPathComponent(name + ".caf")
        let files = FileManager.default
        if files.fileExists(atPath: url.path) {
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return AVURLAsset(url: url)
        }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            removeOld()
            let draft = folder.appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? files.removeItem(at: draft) }
            try await write(asset, to: draft, pace: pace, from: from, to: to, offset: offset)
            // Somebody else may have made the same one meanwhile.
            do { try files.moveItem(at: draft, to: url) } catch { guard files.fileExists(atPath: url.path) else { throw error } }
            return AVURLAsset(url: url)
        } catch let error as RenderError { throw error } catch is CancellationError { throw .cancelled } catch {
            throw .reader("Cannot change the speed of the sound: \(error.localizedDescription)")
        }
    }

    /// Those nobody asked for in three days, and beyond `limit` bytes the ones used longest ago, though never one of the last hour:
    /// it may be playing.
    static func removeOld(in folder: URL = folder, limit: Int = 1_000_000_000) {
        let files = FileManager.default, keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let found = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url: url, age: -(values?.contentModificationDate?.timeIntervalSinceNow ?? 0), size: values?.fileSize ?? 0)
        }
        var total = 0
        for file in found.sorted(by: { $0.age < $1.age }) {
            total += file.size
            if file.age > 3 * 86_400 || (total > limit && file.age > 3600) { try? files.removeItem(at: file.url) }
        }
    }

    private static func write(_ asset: AVURLAsset, to url: URL, pace: Pace, from: Double, to: Double, offset: Double) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw RenderError.reader("no sound") }
        let format = try await track.load(.formatDescriptions).first, input = BlockingTransfer(value: (asset, track, format))
        // Reading waits for the system, so not on a thread of Swift's own.
        try await BlockingIO.run { (flag) throws(RenderError) in
            do {
                let source = try SampleStream(input.value.0, input.value.1, input.value.2, from: from - offset - 1)
                try stretch(source, to: url, pace: pace, from: from, to: to, offset: offset, flag: flag)
            } catch let error as RenderError { throw error } catch { throw .reader(error.localizedDescription) }
        }
    }

    private static func stretch(_ source: SampleStream, to url: URL, pace: Pace, from: Double, to: Double, offset: Double, flag: CancelFlag) throws {
        let rate = source.rate
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(source.channels), interleaved: false)
        else { throw RenderError.reader("unknown sound format") }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: source.channels,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let hop = Int((Self.hop * rate).rounded()), reach = Int((Self.reach * rate).rounded())
        let total = Int((pace.length(from: from, to: to) * rate).rounded())
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hop)), let out = buffer.floatChannelData else {
            throw RenderError.reader("no memory for the sound")
        }
        let rising = (0..<hop).map { Float(0.5 - 0.5 * cos(Double.pi * (Double($0) + 0.5) / Double(hop))) }
        let falling = vDSP.subtract([Float](repeating: 1, count: hop), rising)
        var place = Int(((from - offset) * rate).rounded()), done = 0
        while done < total {
            if flag.isCancelled { throw RenderError.cancelled }
            // Where the next piece belongs: its middle is where the picture is then. If nothing is moved the sound goes on from `ahead`.
            let next = Int(((pace.source(from: from, after: (Double(done) + 1.5 * Double(hop)) / rate) - offset) * rate).rounded()) - hop / 2
            let ahead = place + hop
            try source.load(min(place, next - hop - reach)..<max(ahead, next + reach) + hop)
            let chosen = ahead == next ? next : best(source, after: place, near: next, hop: hop, reach: reach)
            let count = min(hop, total - done)
            for channel in 0..<source.channels {
                let old = source.samples(channel, place, hop)
                let mixed = chosen == ahead ? old : vDSP.add(vDSP.multiply(old, falling), vDSP.multiply(source.samples(channel, chosen - hop, hop), rising))
                mixed.withUnsafeBufferPointer { if let first = $0.baseAddress { out[channel].update(from: first, count: count) } }
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
            (place, done) = (chosen, done + count)
        }
    }

    /// The place near `next` whose sound before it is most like what would have gone on from `place`.
    private static func best(_ source: SampleStream, after place: Int, near next: Int, hop: Int, reach: Int) -> Int {
        let wanted = source.mixed(place, hop), field = source.mixed(next - hop - reach, hop + 2 * reach)
        let energy = vDSP.sumOfSquares(wanted)
        func score(_ shift: Int) -> Float {
            field.withUnsafeBufferPointer { all in
                let piece = UnsafeBufferPointer(rebasing: all[(shift + reach)..<(shift + reach + hop)])
                let likeness = vDSP.dot(wanted, piece) / max(1e-9, (energy * vDSP.sumOfSquares(piece)).squareRoot())
                // Of equals, the one nearest the picture.
                return likeness - 0.05 * Float(abs(shift)) / Float(reach)
            }
        }
        var top = (shift: 0, score: score(0))
        func look(_ shifts: StrideThrough<Int>) {
            for shift in shifts where abs(shift) <= reach { let s = score(shift); if s > top.score { top = (shift, s) } }
        }
        look(stride(from: -reach, through: reach, by: 4))
        look(stride(from: top.shift - 3, through: top.shift + 3, by: 1))
        return next + top.shift
    }
}

/// Decoded samples of a sound file, read forwards and forgotten behind. Silence where the file has none.
private final class SampleStream {
    let rate: Double, channels: Int
    private let asset: AVURLAsset, reader: AVAssetReader, output: AVAssetReaderTrackOutput
    /// Per channel, from sample number `start` of the file.
    private var held: [[Float]], start: Int, ended = false

    init(_ asset: AVURLAsset, _ track: AVAssetTrack, _ format: CMFormatDescription?, from: Double) throws {
        self.asset = asset
        var rate = 48_000.0, channels = 1
        if let format, let info = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            if info.mSampleRate > 0 { rate = info.mSampleRate }
            channels = min(2, max(1, Int(info.mChannelsPerFrame)))
        }
        (self.rate, self.channels) = (rate, channels)
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, from), preferredTimescale: 48_000), end: .positiveInfinity)
        guard reader.startReading() else { throw RenderError.reader(reader.error?.localizedDescription ?? "cannot read the sound") }
        held = Array(repeating: [], count: channels)
        start = Int((max(0, from) * rate).rounded())
    }

    deinit { reader.cancelReading() }

    /// Makes `range` available; what lies before it is forgotten.
    func load(_ range: Range<Int>) throws {
        let behind = min(range.lowerBound - start, held[0].count)
        // Not at every piece, as it moves everything that is held.
        if behind > 48_000 {
            for c in held.indices { held[c].removeFirst(behind) }
            start += behind
        }
        while !ended, start + held[0].count < range.upperBound {
            guard let buffer = output.copyNextSampleBuffer() else {
                if reader.status == .failed { throw RenderError.reader(reader.error?.localizedDescription ?? "cannot read the sound") }
                ended = true
                return
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var values = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            let status = values.withUnsafeMutableBytes { bytes in
                bytes.baseAddress.map { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: $0) } ?? kCMBlockBufferBadPointerParameterErr
            }
            guard status == kCMBlockBufferNoErr else { throw RenderError.reader("cannot read the sound") }
            // Where the file says these samples are; a hole is silence.
            let at = Int((CMSampleBufferGetPresentationTimeStamp(buffer).seconds * rate).rounded()), missing = at - start - held[0].count
            // Decoders may begin before what was asked for.
            let early = missing < -1 ? min(-missing, values.count / channels) : 0
            if early > 0 { values.removeFirst(early * channels) }
            for c in held.indices {
                if missing > 1 { held[c] += [Float](repeating: 0, count: missing) }
                held[c] += channels == 1 ? values : [Float](unsafeUninitializedCapacity: values.count / channels) { part, count in
                    count = values.count / channels
                    values.withUnsafeBufferPointer { all in
                        guard let from = all.baseAddress, let to = part.baseAddress else { return }
                        var one: Float = 1
                        vDSP_vsmul(from + c, channels, &one, to, 1, vDSP_Length(count))
                    }
                }
            }
        }
    }

    func samples(_ channel: Int, _ from: Int, _ count: Int) -> [Float] {
        let low = from - start, all = held[channel]
        if low >= 0, low + count <= all.count { return Array(all[low..<low + count]) }
        return (0..<count).map { all.indices.contains(low + $0) ? all[low + $0] : 0 }
    }

    func mixed(_ from: Int, _ count: Int) -> [Float] {
        let first = samples(0, from, count)
        return channels == 1 ? first : vDSP.add(first, samples(1, from, count))
    }
}
