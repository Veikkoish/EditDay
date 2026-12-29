import Accelerate
import AVFoundation
import EditDayCore
import Foundation

/// Pass 1: decode the composition's mixed audio to interleaved Float32 at 48 kHz, measure it and master it.
enum AudioPass {
    static let sampleRate = 48_000.0
    /// In-memory limit for the decoded audio (≈ 23 min of stereo, ≈ 46 min of mono). The SIM raw is ~22 MB.
    /// TODO: stream longer programs (two decode passes, measure then gain+limit per chunk) — see Known debt.
    static let maxInMemoryBytes = 512 * 1024 * 1024

    struct Mastered: Sendable {
        var samples: [Float]
        let channels: Int
        let loudnessIn: Loudness
        let gainDB: Double
    }

    static func pcmSettings(channels: Int, rate: Double = sampleRate) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    /// Reads the mixed audio of `built`, exactly `frames` long (padded with silence / truncated), off the
    /// cooperative pool (see `BlockingIO`).
    static func read(_ built: BuiltComposition, frames: Int, only wanted: (@Sendable (CMPersistentTrackID) -> Bool)? = nil) async throws(RenderError) -> [Float] {
        let channels = built.audioChannels
        let bytes = frames * channels * MemoryLayout<Float>.size
        guard bytes <= maxInMemoryBytes else { throw .audioTooLong(seconds: Double(frames) / sampleRate) }
        // Tracks of one reading rate share a read (see `SoundResampler`).
        var byRate: [Double: [AVAssetTrack]] = [:]
        for track in built.audioTracks where wanted?(track.trackID) ?? true {
            let formats: [CMFormatDescription]
            do { formats = try await track.load(.formatDescriptions) } catch { throw .reader("audio track: \(error.localizedDescription)") }
            byRate[SoundResampler.readingRate(formats), default: []].append(track)
        }
        let source = BlockingTransfer(value: (composition: built.composition, groups: byRate.sorted { $0.key < $1.key }, mix: built.audioMix()))
        return try await BlockingIO.run { (flag) throws(RenderError) -> [Float] in
            var samples = [Float](repeating: 0, count: frames * channels)
            for group in source.value.groups {
                let part = try decode(source.value.composition, tracks: group.value, rate: group.key, mix: source.value.mix, channels: channels,
                                      frames: frames, flag: flag)
                if source.value.groups.count == 1 { samples = part } else { vDSP.add(samples, part, result: &samples) }
            }
            return samples
        }
    }

    /// `read` with 4 ms fades where sound is cut off, so nothing clicks: camera sound at every join, trimmed tracks and
    /// overlay sound at their own ends, everything at the end of the video. Each fades alone, so music never dips.
    static func readFaded(_ built: BuiltComposition, frames: Int) async throws(RenderError) -> [Float] {
        func faded(_ ids: Set<CMPersistentTrackID>, _ ranges: [Range<Double>]) async throws(RenderError) -> [Float] {
            var samples = try await read(built, frames: frames) { ids.contains($0) }
            applyJoinFades(&samples, channels: built.audioChannels, ranges: ranges)
            return samples
        }
        let cut = built.cutTrackIDs, whole = 0..<Double(frames) / sampleRate
        var samples = try await faded(cut, built.joinRanges.map { $0.start.seconds..<$0.end.seconds })
        // Tracks that never play at the same time share a read.
        var groups: [(ids: Set<CMPersistentTrackID>, ranges: [Range<Double>])] = []
        for (id, range) in built.trimmedTracks.sorted(by: { ($0.value.start, $0.key) < ($1.value.start, $1.key) }) {
            let span = range.start.seconds..<min(whole.upperBound, max(range.start.seconds, range.end.seconds))
            if let i = groups.firstIndex(where: { ($0.ranges.last?.upperBound ?? 0) <= span.lowerBound }) {
                groups[i].ids.insert(id); groups[i].ranges.append(span)
            } else { groups.append(([id], [span])) }
        }
        let steady = Set(built.audioTrackIDs).subtracting(cut).subtracting(built.trimmedTracks.keys)
        if !steady.isEmpty { groups.append((steady, [whole])) }
        for group in groups { vDSP.add(samples, try await faded(group.ids, group.ranges), result: &samples) }
        return samples
    }

    /// Blocking decode loop; runs on the `BlockingIO` queue. Reads at `rate`, returns 48 kHz.
    private static func decode(_ composition: AVComposition, tracks: [AVAssetTrack], rate: Double, mix: AVAudioMix?, channels: Int, frames: Int,
                               flag: CancelFlag) throws(RenderError) -> [Float] {
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: composition) } catch {
            throw .reader("audio reader: \(error.localizedDescription)")
        }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcmSettings(channels: channels, rate: rate))
        output.audioMix = mix
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw .reader("cannot add audio mix output") }
        reader.add(output)
        guard reader.startReading() else {
            throw .reader("audio read failed to start: \(reader.error?.localizedDescription ?? "?")")
        }
        let wanted = frames * channels
        var samples: [Float] = []
        samples.reserveCapacity(wanted)
        if rate == sampleRate {
            while let buffer = output.copyNextSampleBuffer() {
                if flag.isCancelled { reader.cancelReading(); throw .cancelled }
                try append(buffer, to: &samples)
            }
        } else {
            guard let resampler = SoundResampler(from: rate, channels: channels) else { throw .reader("cannot convert sound of \(rate) Hz") }
            var failure: RenderError?
            func part() -> [Float]? {
                guard failure == nil, let buffer = output.copyNextSampleBuffer() else { return nil }
                if flag.isCancelled { reader.cancelReading(); return nil }
                var part: [Float] = []
                do { try append(buffer, to: &part) } catch { failure = error }
                return part
            }
            do { while let part = try resampler.next(part) { samples += part } } catch { throw .reader("audio: \(error.localizedDescription)") }
            if let failure { throw failure }
        }
        if flag.isCancelled { throw .cancelled }
        if reader.status == .failed {
            throw .reader("audio decode failed: \(reader.error?.localizedDescription ?? "?")")
        }
        if samples.count > wanted { samples.removeLast(samples.count - wanted) }
        if samples.count < wanted { samples.append(contentsOf: repeatElement(0, count: wanted - samples.count)) }
        return samples
    }

    /// Join fade length: 4 ms.
    static let joinFadeSeconds = 0.004

    /// Applies a raised-cosine fade-in at the start and fade-out at the end of every segment (output time), so cut
    /// points don't click. `ranges` are in seconds; fades are clamped to half the segment length.
    static func applyJoinFades(_ samples: inout [Float], channels: Int, ranges: [Range<Double>],
                               sampleRate: Double = sampleRate) {
        let channels = max(1, channels)
        let total = samples.count / channels
        let fadeFrames = max(1, Int((joinFadeSeconds * sampleRate).rounded()))
        let ramp = (0..<fadeFrames).map { k in Float(0.5 - 0.5 * cos(Double.pi * (Double(k) + 0.5) / Double(fadeFrames))) }
        samples.withUnsafeMutableBufferPointer { s in
            for range in ranges {
                let start = max(0, min(total, Int((range.lowerBound * sampleRate).rounded())))
                let end = max(start, min(total, Int((range.upperBound * sampleRate).rounded())))
                let n = min(fadeFrames, (end - start) / 2)
                guard n > 0 else { continue }
                for k in 0..<n {
                    let g = n == fadeFrames ? ramp[k] : Float(0.5 - 0.5 * cos(Double.pi * (Double(k) + 0.5) / Double(n)))
                    for c in 0..<channels {
                        s[(start + k) * channels + c] *= g
                        s[(end - 1 - k) * channels + c] *= g
                    }
                }
            }
        }
    }

    private static func append(_ buffer: CMSampleBuffer, to samples: inout [Float]) throws(RenderError) {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return }
        let length = CMBlockBufferGetDataLength(block)
        let count = length / MemoryLayout<Float>.size
        guard count > 0 else { return }
        let start = samples.count
        samples.append(contentsOf: repeatElement(0, count: count))
        let status = samples.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                              destination: base + start * MemoryLayout<Float>.size)
        }
        guard status == noErr else { throw .reader("CMBlockBuffer copy failed (\(status))") }
    }

    /// AAC encoding overshoots inter-sample peaks by a few tenths of a dB (measured +0.07 dB on the SIM raw at a
    /// −1 dBTP limit, enough to fail TP ≤ −1), so the limiter runs this far below the target ceiling.
    static let codecHeadroomDB = 0.5

    /// Measures, applies gain, limits to the ceiling (minus codec headroom), and nudges the gain (≤ 3 more tries)
    /// if limiting pulled the integrated loudness more than 0.15 LU under the target.
    static func master(_ input: [Float], channels: Int, target: AudioTarget, using dsp: any AudioMastering)
        -> Mastered
    {
        let loudnessIn = dsp.measure(samples: input, sampleRate: sampleRate, channels: channels)
        var gain = GainRule.gainDB(measured: loudnessIn, target: target)
        var output = input
        for attempt in 0..<4 {
            output = input
            let linear = Float(pow(10, gain / 20))
            if gain != 0 { for i in output.indices { output[i] *= linear } }
            dsp.limit(&output, sampleRate: sampleRate, channels: channels, ceilingDBTP: target.truePeakDBTP - codecHeadroomDB)
            guard gain > 0, attempt < 3 else { break }
            let after = dsp.measure(samples: output, sampleRate: sampleRate, channels: channels).integratedLUFS
            let shortfall = target.integratedLUFS - after
            guard shortfall > 0.15, gain < GainRule.maxGainDB else { break }
            gain = min(gain + shortfall, GainRule.maxGainDB)
        }
        return Mastered(samples: output, channels: channels, loudnessIn: loudnessIn, gainDB: gain)
    }
}
