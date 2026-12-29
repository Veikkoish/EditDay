import AVFoundation
import EditDayCore
import Foundation
import Testing
import VideoToolbox
@testable import EditDayMedia
@testable import EditDayPipeline

/// When the hardware decoder is taken, macOS decodes in software and labels frames with the colours named in the stream. For HDR footage it
/// then converted them by itself, and the compositor did so again: a whole export in the wrong colours (seen in full test runs).
@Suite(.heavyMedia) struct SoftwareDecodingTests {
    @Test(.enabled(if: hasFFmpeg), arguments: ["libx265", "libx264"])
    func framesDecodedInSoftwareAreLabelledLikeThoseFromHardware(encoder: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("softdec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let media = dir.appendingPathComponent("a.mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        p.arguments = ["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x240:r=30:d=0.2", "-c:v", encoder]
            + (encoder == "libx265" ? ["-pix_fmt", "yuv420p10le", "-tag:v", "hvc1", "-x265-params", "log-level=0:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc"]
                                    : ["-pix_fmt", "yuv420p", "-x264-params", "colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc"])
            + ["-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc", media.path]
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)

        let asset = AVURLAsset(url: media), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let recorded = try #require(try await track.load(.formatDescriptions).first)
        let color = try #require(RecordedColor(recorded))
        #expect(try await Self.decodedTransfer(asset, as: try #require(color.labelled709(recorded))) == kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        #expect(try await Self.decodedTransfer(asset, as: try #require(color.labelled709(recorded)), key: kCVImageBufferYCbCrMatrixKey)
            == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
    }

    /// The label of the first frame, decoded in software with `format`.
    private static func decodedTransfer(_ asset: AVAsset, as format: CMFormatDescription, key: CFString = kCVImageBufferTransferFunctionKey) async throws -> String? {
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        nonisolated(unsafe) let first = await withTaskExecutorPreference(ReaderThreads.shared) {
            var first = output.copyNextSampleBuffer()
            while let marker = first, CMSampleBufferGetDataBuffer(marker) == nil { first = output.copyNextSampleBuffer() }
            return first
        }
        let sample = try #require(first), data = try #require(CMSampleBufferGetDataBuffer(sample))
        var copy: CMSampleBuffer?, size = CMSampleBufferGetSampleSize(sample, at: 0), timing = CMSampleTimingInfo()
        CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing)
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: data, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                  sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &copy)
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
                                     decoderSpecification: [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false] as CFDictionary,
                                     imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
        let decoder = try #require(session)
        defer { VTDecompressionSessionInvalidate(decoder) }
        nonisolated(unsafe) var label: String?
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: try #require(copy), flags: [], infoFlagsOut: nil) { _, _, image, _, _ in
            label = image.flatMap { CVBufferCopyAttachment($0, key, nil) as? String }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(decoder)
        return label
    }

    private static func hvcC(_ sps: [UInt8]) -> Data {
        Data([UInt8](repeating: 1, count: 22) + [2, 0x20, 0, 1, 0, 3, 0x40, 1, 9, 0x21, 0, 1, 0, UInt8(sps.count)] + sps)
    }

    /// A stream without the label and a damaged one are left as they are.
    @Test func otherStreamsAreLeftAlone() {
        let code = BitstreamColor.Code(primaries: 9, transfer: 18, matrix: 9)
        let atom = Self.hvcC([0x42, 1, 0x64, 0, 0x1F, 0xAC, 0xD9, 0x40, 0x50])
        for damaged in [atom, atom.prefix(30), atom.dropLast(3), Data()] { #expect(BitstreamColor.labelled709(hvcC: damaged, code: code) == nil) }
    }

    /// Changing the label can make bytes that need a guard byte, and the other way round.
    @Test func guardBytesSurvive() {
        for bytes in [[0, 0, 1, 5], [0, 0, 0, 0, 3], [9, 0, 0, 3, 0, 0, 2], [0, 0]] as [[UInt8]] {
            #expect(BitstreamColor.unescaped(BitstreamColor.escaped(bytes)[...]) == bytes)
        }
        // "Described", then 9 16 9, one bit off the byte grid. In the second one the new label starts after two zero bytes.
        let code = BitstreamColor.Code(primaries: 9, transfer: 16, matrix: 9)
        #expect(BitstreamColor.labelled709(hvcC: Self.hvcC([0x42, 1, 0xFF, 0x84, 0x88, 0x04, 0x80]), code: code)
            == Self.hvcC([0x42, 1, 0xFF, 0x80, 0x80, 0x84, 0x80]))
        // Bit by bit: 0000 0001 | 0000 1001 | 0001 0000 | 0000 1001 becomes 01 01 01 09 and needs a 3 after the zeros.
        #expect(BitstreamColor.labelled709(hvcC: Self.hvcC([0x42, 1, 0xFF, 0, 0, 3, 1, 9, 16, 9, 7]), code: code)
            == Self.hvcC([0x42, 1, 0xFF, 0, 0, 3, 1, 1, 1, 9, 7]))
    }
}
