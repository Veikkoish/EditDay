import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
import VideoToolbox
@testable import EditDayPipeline

/// Phones record HDR by default. It must look the same in stills, exports and the files made from it. The proxy comes from Apple's own
/// converter, and being Rec.709 beside an HDR overlay it also covers mixed footage.
@Suite struct HDRFootageTests {
    @Test(.enabled(if: hasFFmpeg), arguments: [false, true])
    func stillsExportsProxiesAndReversedClipsAgreeOnHDRFootage(dolbyVision: Bool) async throws {
        let f = try SessionFixture()
        defer { withExtendedLifetime(f) {} }
        let media = f.dir.appendingPathComponent("media/a.mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        // Smooth colours that do not move, so any difference is a colour difference.
        p.arguments = ["-y", "-v", "error", "-f", "lavfi", "-i", "gradients=s=540x960:r=30:d=4:seed=3:c0=0x204080:c1=0xE0A060:x0=0:y0=0:x1=540:y1=960:speed=0.00001",
                       "-f", "lavfi", "-i", "sine=440:d=4", "-shortest", "-pix_fmt", "yuv420p10le", "-c:v", "libx265", "-tag:v", "hvc1", "-crf", "10",
                       "-x265-params", "log-level=0:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc",
                       "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc", "-c:a", "aac", media.path]
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        if dolbyVision { try await Self.addDolbyVision(to: media) }
        try f.store.mutate(command: "test") { p in
            p.sources = [Source(id: "a", mediaId: "sha256:x", path: "media/a.mov", role: .talent, duration: 4)]
            p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 3)]
            var overlay = Cutaway(id: "k1", start: .t(1.3), end: .t(1.8), kind: .video, asset: "media/a.mov")
            overlay.manualRange = 1.3...1.8
            overlay.lane = -1
            p.cutaways = [overlay]
            return "setup"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let content = await session.content
        let original = try await StillFrame.image(content: content, atOutput: 1)

        // The first frame, a later one and an overlay of the same footage.
        let out = f.dir.appendingPathComponent("o.mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: out, projectDir: f.dir)
        let exported = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        exported.requestedTimeToleranceBefore = .zero
        exported.requestedTimeToleranceAfter = .zero
        for time in [0, 1.0 / 30, 1, 1.5] {
            let frame = try await exported.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
            #expect(Self.difference(original, frame) < 2.5, "export at \(time): \(Self.difference(original, frame))")
        }

        for (time, frame) in try await Self.played(session) {
            #expect(Self.difference(original, frame) < 2.5, "playing at \(time): \(Self.difference(original, frame))")
        }

        let source = try #require(content.inputs.project.sources.first)
        let proxies = PreviewProxies(projectDir: f.dir)
        _ = try await proxies.generate(source, original: media)
        var proxied = content
        proxied.inputs.sources = proxies.sources(for: content.inputs)
        #expect(proxied.inputs.sources["a"] != content.inputs.sources["a"])
        let small = try await StillFrame.image(content: proxied, atOutput: 1)
        #expect(Self.difference(original, small) < 2.5, "proxy: \(Self.difference(original, small))")

        try await session.reverseClips([.picture("c1")])
        let turned = try await StillFrame.image(content: await session.content, atOutput: 1)
        #expect(Self.difference(original, turned) < 2.5, "reversed: \(Self.difference(original, turned))")
    }

    /// Frames the app's player shows: after opening, while playing and after a seek.
    @MainActor static func played(_ session: ProjectSession) async throws -> [(Double, CGImage)] {
        let preview = try await PreviewBuilder.makePlayerItem(session)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        preview.playerItem.add(output)
        let player = AVPlayer(playerItem: preview.playerItem)
        player.isMuted = true
        var frames: [(Double, CGImage)] = []
        func collect(_ count: Int) async throws {
            let wanted = frames.count + count
            // The full run keeps every decoder busy: a frame may take long, but it has to come.
            let deadline = ContinuousClock.now + .seconds(60)
            while frames.count < wanted, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
                let time = preview.playerItem.currentTime()
                guard output.hasNewPixelBuffer(forItemTime: time),
                      let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { continue }
                var image: CGImage?
                VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
                frames.append((time.seconds, try #require(image)))
            }
            try #require(frames.count >= wanted)
        }
        try await collect(1)
        player.play()
        try await collect(5)
        player.pause()
        await player.seek(to: CMTime(seconds: 1.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await collect(1)
        return frames
    }

    /// Encodes `url` again as an iPhone would: HLG with Dolby Vision 8.4 metadata.
    static func addDolbyVision(to url: URL) async throws {
        let asset = AVURLAsset(url: url), out = url.deletingLastPathComponent().appendingPathComponent("dv.mov")
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset), writer = try AVAssetWriter(outputURL: out, fileType: .mov)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 540, AVVideoHeightKey: 960,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020],
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                                              kVTCompressionPropertyKey_HDRMetadataInsertionMode as String: kVTHDRMetadataInsertionMode_Auto as String]])
        reader.add(output)
        writer.add(input)
        reader.startReading()
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        while let sample = output.copyNextSampleBuffer() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            input.append(sample)
        }
        input.markAsFinished()
        await writer.finishWriting()
        let made = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        let format = try #require(try await made.load(.formatDescriptions).first)
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
        try #require((atoms as? [String: Any])?["dvvC"] != nil)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: out)
    }

    /// Largest mean difference (0–255) of red, green and blue.
    static func difference(_ a: CGImage, _ b: CGImage) -> Double {
        func pixels(_ i: CGImage) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: 90 * 160 * 4)
            out.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: 90, height: 160, bitsPerComponent: 8, bytesPerRow: 360,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
                    .draw(i, in: CGRect(x: 0, y: 0, width: 90, height: 160))
            }
            return out
        }
        let x = pixels(a), y = pixels(b)
        return (0..<3).map { c in stride(from: c, to: x.count, by: 4).reduce(0.0) { $0 + abs(Double(x[$1]) - Double(y[$1])) } / 14_400 }.max() ?? 0
    }
}
