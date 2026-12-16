import AVFoundation
import Accelerate
import Foundation

/// ITU-R BS.1770-4 / EBU R128 integrated loudness, true peak and sample peak.
///
/// - K-weighting per sample rate (see `KWeighting`), mean square per channel, channel weights 1.0 for the first
///   three channels (L, R, C) and 1.41 for surrounds; with 6 channels the 5.1 order L R C LFE Ls Rs is assumed and
///   the LFE is excluded (weight 0).
/// - 400 ms gating blocks with 75 % overlap (100 ms hop), absolute gate −70 LUFS, relative gate −10 LU.
/// - Integrated loudness is floored at −70 LUFS when no block passes the gates (silence, < 400 ms of audio).
/// - True peak via 4× polyphase oversampling (`TruePeak`); peaks are floored at −144 dB.
public enum LoudnessMeter {
    /// Measures interleaved Float samples (full scale = ±1.0).
    public static func measure(samples: [Float], sampleRate: Double, channels: Int) -> Loudness {
        let channels = max(1, channels)
        let frames = samples.count / channels
        guard frames > 0, sampleRate > 0 else {
            return Loudness(integratedLUFS: DSP.loudnessFloorLUFS, truePeakDBTP: DSP.peakFloorDB,
                            samplePeakDBFS: DSP.peakFloorDB)
        }
        return samples.withUnsafeBufferPointer { buffer in
            let integrated = integratedLoudness(buffer, sampleRate: sampleRate, channels: channels, frames: frames)
            var samplePeak: Float = 0
            if let base = buffer.baseAddress {
                vDSP_maxmgv(base, 1, &samplePeak, vDSP_Length(frames * channels))
            }
            let truePeak = max(samplePeak, TruePeak.peak(buffer, channels: channels, frames: frames))
            return Loudness(
                integratedLUFS: integrated,
                truePeakDBTP: DSP.amplitudeToDB(Double(truePeak)),
                samplePeakDBFS: DSP.amplitudeToDB(Double(samplePeak)))
        }
    }

    /// Decodes the first audio track of any AVFoundation-readable file to Float32 at its native rate and channel
    /// count, then measures it.
    public static func measure(file: URL) async throws(AudioDSPError) -> Loudness {
        let decoded = try await AudioFileReader.readFloat(url: file)
        return measure(samples: decoded.samples, sampleRate: decoded.sampleRate, channels: decoded.channels)
    }

    static func channelWeight(_ index: Int, channels: Int) -> Double {
        if channels == 6 && index == 3 { return 0 }  // LFE in 5.1
        return index < 3 ? 1.0 : 1.41
    }

    static func integratedLoudness(
        _ buffer: UnsafeBufferPointer<Float>, sampleRate: Double, channels: Int, frames: Int
    ) -> Double {
        let hop = Int((sampleRate * 0.1).rounded())
        guard hop > 0 else { return DSP.loudnessFloorLUFS }
        let segments = frames / hop
        guard segments >= 4 else { return DSP.loudnessFloorLUFS }

        // Weighted sum of K-weighted squares per 100 ms segment, across channels.
        var segmentEnergy = [Double](repeating: 0, count: segments)
        for c in 0..<channels {
            let weight = channelWeight(c, channels: channels)
            guard weight > 0 else { continue }
            let squares = KWeighting.weightedSquares(
                buffer, channel: c, channels: channels, frames: frames, sampleRate: sampleRate)
            squares.withUnsafeBufferPointer { sq in
                guard let s = sq.baseAddress else { return }
                for i in 0..<segments {
                    var sum = 0.0
                    vDSP_sveD(s + i * hop, 1, &sum, vDSP_Length(hop))
                    segmentEnergy[i] += weight * sum
                }
            }
        }

        // 400 ms blocks = 4 consecutive segments; mean square over the block.
        let blockCount = segments - 3
        let blockLength = Double(4 * hop)
        var blocks = [Double](repeating: 0, count: blockCount)
        for j in 0..<blockCount {
            blocks[j] = (segmentEnergy[j] + segmentEnergy[j + 1] + segmentEnergy[j + 2] + segmentEnergy[j + 3])
                / blockLength
        }
        return gate(blocks)
    }

    /// Two-stage gating in the energy domain; returns integrated LUFS (≥ −70).
    static func gate(_ blocks: [Double]) -> Double {
        func lufs(_ z: Double) -> Double { -0.691 + 10 * log10(z) }
        let absoluteThreshold = pow(10, (DSP.loudnessFloorLUFS + 0.691) / 10)
        let aboveAbsolute = blocks.filter { $0 > absoluteThreshold }
        guard !aboveAbsolute.isEmpty else { return DSP.loudnessFloorLUFS }
        let relativeLUFS = lufs(aboveAbsolute.reduce(0, +) / Double(aboveAbsolute.count)) - 10
        let relativeThreshold = pow(10, (relativeLUFS + 0.691) / 10)
        let gated = aboveAbsolute.filter { $0 > relativeThreshold }
        guard !gated.isEmpty else { return DSP.loudnessFloorLUFS }
        return max(DSP.loudnessFloorLUFS, lufs(gated.reduce(0, +) / Double(gated.count)))
    }
}

/// Decodes audio files to interleaved Float32 via AVAssetReader.
enum AudioFileReader {
    struct Decoded: Sendable {
        var samples: [Float]
        var sampleRate: Double
        var channels: Int
    }

    static func readFloat(url: URL) async throws(AudioDSPError) -> Decoded {
        let path = url.path
        let asset = AVURLAsset(url: url)
        let track: AVAssetTrack
        do {
            guard let first = try await asset.loadTracks(withMediaType: .audio).first else {
                throw AudioDSPError.noAudioTrack(path: path)
            }
            track = first
        } catch let error as AudioDSPError {
            throw error
        } catch {
            throw AudioDSPError.unreadable(path: path, message: error.localizedDescription)
        }
        let input = BlockingTransfer(value: (asset: asset, track: track))
        return try await BlockingIO.run { (flag) throws(AudioDSPError) -> Decoded in
            try decode(asset: input.value.asset, track: input.value.track, path: path, flag: flag)
        }
    }

    /// Blocking decode loop; runs on the `BlockingIO` queue.
    private static func decode(asset: AVURLAsset, track: AVAssetTrack, path: String, flag: CancelFlag)
        throws(AudioDSPError) -> Decoded
    {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw AudioDSPError.unreadable(path: path, message: error.localizedDescription)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw AudioDSPError.unsupportedFormat(path: path, message: "cannot decode audio track to Float32 PCM")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw AudioDSPError.unreadable(
                path: path, message: reader.error?.localizedDescription ?? "audio reader failed to start")
        }

        var samples: [Float] = []
        var sampleRate = 0.0
        var channels = 0
        while let buffer = output.copyNextSampleBuffer() {
            if flag.isCancelled {
                reader.cancelReading()
                throw AudioDSPError.unreadable(path: path, message: "cancelled")
            }
            if sampleRate == 0, let format = CMSampleBufferGetFormatDescription(buffer),
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
            {
                sampleRate = asbd.mSampleRate
                channels = Int(asbd.mChannelsPerFrame)
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: count))
            let status = samples.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                    destination: base + start * MemoryLayout<Float>.size)
            }
            guard status == noErr else {
                throw AudioDSPError.unreadable(path: path, message: "CMBlockBuffer copy failed (\(status))")
            }
        }
        if reader.status == .failed {
            throw AudioDSPError.unreadable(path: path, message: reader.error?.localizedDescription ?? "decode failed")
        }
        guard sampleRate > 0, channels > 0 else { throw AudioDSPError.noAudioTrack(path: path) }
        return Decoded(samples: samples, sampleRate: sampleRate, channels: channels)
    }
}
