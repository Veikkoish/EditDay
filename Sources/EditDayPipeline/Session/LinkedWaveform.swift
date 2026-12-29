import AVFoundation
import EditDayCore
import Foundation

/// Source-time peaks survive ripple edits. The view remaps them using current segments.
public actor LinkedWaveform {
    public static let shared = LinkedWaveform()
    public static let rate = 200
    private struct Key: Hashable {
        let url: URL
        let modified: Date?
    }
    private var cache: [Key: [UInt8]] = [:]
    private let limit = 8 * 1024 * 1024
    private var activeDecodes = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func acquireDecoder() async {
        if activeDecodes < 2 {
            activeDecodes += 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    private func releaseDecoder() {
        if waiting.isEmpty {
            activeDecodes -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }

    public func peaks(projectDir: URL, ids: Set<String>) async -> [String: [UInt8]] {
        guard let project = try? ProjectStore(directory: projectDir).load() else { return [:] }
        var result: [String: [UInt8]] = [:]
        for source in project.sources where ids.contains(source.id) {
            guard !Task.isCancelled else { break }
            let url = projectDir.appendingPathComponent(source.path)
            let values = await peaks(file: url)
            guard !Task.isCancelled else { break }
            result[source.id] = values
        }
        return result
    }

    /// Peaks (200 per second, audio time) of any audio file, e.g. an imported track. Cached like source peaks.
    public func peaks(file url: URL) async -> [UInt8] {
        let key = Key(url: url, modified: try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate)
        if let cached = cache[key] { return cached }
        await acquireDecoder()
        defer { releaseDecoder() }
        guard !Task.isCancelled else { return [] }
        if let cached = cache[key] { return cached }
        let values = await Self.decode(url)
        guard !Task.isCancelled else { return values }
        while cache.count >= 32 || cache.values.reduce(values.count, { $0 + $1.count }) > limit {
            guard let first = cache.keys.first else { break }
            cache.removeValue(forKey: first)
        }
        if values.count <= limit { cache[key] = values }
        return values
    }

    static func decode(_ url: URL) async -> [UInt8] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let input = Input(asset: asset, track: track)
        // Reading waits for the system, so not on a thread of Swift's own.
        return await BlockingIO.run { flag in read(input, flag) }
    }

    /// `@unchecked Sendable`: only touched by the one body on `BlockingIO`'s queue that `decode` waits for.
    private struct Input: @unchecked Sendable {
        let asset: AVURLAsset, track: AVAssetTrack
    }

    private static func read(_ input: Input, _ flag: CancelFlag) -> [UInt8] {
        guard let reader = try? AVAssetReader(asset: input.asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: input.track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        var peaks: [UInt8] = []
        while let buffer = output.copyNextSampleBuffer() {
            if flag.isCancelled { reader.cancelReading(); return [] }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let pts = buffer.presentationTimeStamp.seconds
            guard length > 0, pts.isFinite, abs(pts) < 86400 else { continue }
            var samples = [Int16](repeating: 0, count: length / 2)
            let status = samples.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count, destination: base)
            }
            guard status == noErr else { continue }
            let start = Int((pts * 16000).rounded())
            for (i, sample) in samples.enumerated() where start + i >= 0 {
                let bin = (start + i) / (16000 / rate)
                if bin >= peaks.count { peaks.append(contentsOf: repeatElement(0, count: bin + 1 - peaks.count)) }
                peaks[bin] = max(peaks[bin], UInt8(clamping: sample.magnitude >> 7))
            }
        }
        return reader.status == .completed ? peaks : []
    }
}
