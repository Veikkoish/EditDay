import AVFoundation

/// Turns decoded sound of another rate into 48 kHz, in one go or piece by piece, without a shift.
///
/// AVAssetReader does this itself when asked for 48 kHz, but for compressed sound (44.1 kHz AAC, as cameras and phones record it) up to 8
/// of 100 reads had a hole of about 16 samples in the first 0.1 s: a click, in an export or baked into a made file. It never happened
/// when read at the recording's own rate, so such sound is read like that and converted here.
final class SoundResampler {
    static let rate = 48_000.0

    private let converter: AVAudioConverter
    private let input: AVAudioFormat, output: AVAudioPCMBuffer
    private let channels: Int

    /// `channels`: 1 or 2, interleaved. Nil for a rate that cannot be converted.
    init?(from rate: Double, channels: Int) {
        guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: true),
              let wanted = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: AVAudioChannelCount(channels), interleaved: true),
              let converter = AVAudioConverter(from: input, to: wanted),
              let output = AVAudioPCMBuffer(pcmFormat: wanted, frameCapacity: 16_384) else { return nil }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        (self.converter, self.input, self.output, self.channels) = (converter, input, output, channels)
    }

    /// The next piece at 48 kHz, nil at the end. `supply` hands over what comes next, nil when there is no more.
    func next(_ supply: () -> [Float]?) throws(MediaError) -> [Float]? {
        var failure: NSError?
        let status = withoutActuallyEscaping(supply) { supply in
            // `convert` calls the block before it returns, on this thread.
            nonisolated(unsafe) let supply = supply
            let input = input, channels = channels
            return converter.convert(to: output, error: &failure) { _, status in
                while let samples = supply() {
                    let frames = AVAudioFrameCount(samples.count / channels)
                    guard frames > 0 else { continue }
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames), let to = buffer.floatChannelData?[0] else { break }
                    samples.withUnsafeBufferPointer { if let from = $0.baseAddress { to.update(from: from, count: Int(frames) * channels) } }
                    buffer.frameLength = frames
                    status.pointee = .haveData
                    return buffer
                }
                status.pointee = .endOfStream
                return nil
            }
        }
        guard status != .error else { throw .unreadable(path: "", message: failure?.localizedDescription ?? "cannot convert the sound") }
        guard output.frameLength > 0, let samples = output.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength) * channels))
    }

    /// The rate to read a track at: 48 kHz, but its own when it is compressed at another one.
    static func readingRate(_ formats: [CMFormatDescription]) -> Double {
        for format in formats where CMFormatDescriptionGetMediaSubType(format) != kAudioFormatLinearPCM {
            // What comes out of the decoder: HE-AAC names half of it as its own rate.
            let decoded = CMAudioFormatDescriptionGetRichestDecodableFormat(format)?.pointee.mASBD.mSampleRate
            let own = decoded ?? CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mSampleRate ?? 0
            if own > 0, own != rate { return own }
        }
        return rate
    }
}
