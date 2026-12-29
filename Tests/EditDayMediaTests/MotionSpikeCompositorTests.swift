import AppKit
import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
import VideoToolbox
@testable import EditDayMedia

/// Phase 6 Task A, gates c1–c3: an HEVC-with-alpha clip fed through the existing video-cutaway path
/// (`kind: "video"`; `kind: motion` lands in A2/B) over a solid #3366CC talent clip.
/// The overlay is `EDITDAY_SPIKE_CLIP` (the `gradient.html` clip from `eday motion spike`, ≥ 2 s, 1080×1920) when set,
/// else a CG-drawn clip with the same layout: white ramp (y 300–400, alpha 0→1), white text with a dark outline
/// (y 560–720), 55 % black scrim (y 1000–1500). Expected = premultiplied source-over of the *decoded* overlay onto
/// the *decoded* base, so the 709 round trip does not eat the tolerance.
@Suite(.heavyMedia, .serialized) struct MotionSpikeCompositorTests {
    static let size = (w: 1080, h: 1920)

    struct Img: Sendable {
        let px: [UInt8]   // RGBA, premultiplied, top-left origin
        let w: Int, h: Int
        func at(_ x: Int, _ y: Int, _ c: Int) -> Int { Int(px[(y * w + x) * 4 + c]) }
    }

    /// White caption card inside the scrim band (canvas px at 1080 wide, scaled to the canvas).
    struct WhiteCaption: LayerProvider {
        func caption(index: Int, text: String, canvas: CGSize) -> OverlayImage? {
            guard let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            guard let image = ctx.makeImage() else { return nil }
            let s = canvas.width / 1080
            return OverlayImage(image: image, frame: CGRect(x: 340 * s, y: 1200 * s, width: 400 * s, height: 100 * s))
        }
        func still(cutawayID: String, canvas: CGSize) -> OverlayImage? { nil }
    }

    // MARK: clips

    static func bgraBuffer(_ draw: (CGContext) -> Void) throws -> CVPixelBuffer {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, size.w, size.h, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [String: Int]()] as CFDictionary, &out)
        let buffer = try #require(out)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let ctx = try #require(CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: size.w, height: size.h, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        ctx.clear(CGRect(x: 0, y: 0, width: size.w, height: size.h))
        ctx.translateBy(x: 0, y: CGFloat(size.h))
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx)
        return buffer
    }

    static func writeClip(_ url: URL, codec: AVVideoCodecType, seconds: Double, buffer: CVPixelBuffer) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var compression: [String: Any] = [:]
        if codec == .hevcWithAlpha {
            // Not for H.264: its software encoder knows no quality, and AVFoundation then ends the process.
            compression[AVVideoQualityKey] = 0.9
            compression[kVTCompressionPropertyKey_AlphaChannelMode as String] = kVTAlphaChannelMode_PremultipliedAlpha
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec, AVVideoWidthKey: size.w, AVVideoHeightKey: size.h,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for n in 0..<Int(seconds * 30) {
            var waited = 0
            while !input.isReadyForMoreMediaData {  // bounded: a failed writer never becomes ready
                guard writer.status == .writing, waited < 10_000 else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "writer stalled: \(String(describing: writer.error))"])
                }
                try await Task.sleep(for: .milliseconds(2)); waited += 2
            }
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed, "\(String(describing: writer.error))")
    }

    static func syntheticOverlay(_ url: URL) async throws {
        let buffer = try bgraBuffer { ctx in
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 1)] as CFArray
            if let ramp = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: 300, width: size.w, height: 100))
                ctx.drawLinearGradient(ramp, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size.w, y: 0), options: [])
                ctx.restoreGState()
            }
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
            ctx.fill(CGRect(x: 0, y: 1000, width: size.w, height: 500))
            let font = NSFont.systemFont(ofSize: 120, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white,
                                                        .strokeColor: NSColor(white: 0.1, alpha: 1), .strokeWidth: -5]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSAttributedString(string: "Calm 42", attributes: attrs).draw(at: CGPoint(x: 80, y: 570))
            NSGraphicsContext.restoreGraphicsState()
        }
        try await writeClip(url, codec: .hevcWithAlpha, seconds: 2, buffer: buffer)
    }

    // MARK: pixels

    /// Pixels of `image` drawn in its own color space (no conversion), RGBA premultiplied.
    static func pixels(_ image: CGImage) -> Img {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let space = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        px.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: space.model == .rgb ? space : CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return Img(px: px, w: w, h: h)
    }

    /// Decoded overlay frame `index` (AVAssetReader 32BGRA → RGBA), optionally 2×2 box-averaged. The blocking
    /// `copyNextSampleBuffer` loop runs on `BlockingIO`, never on the cooperative pool.
    static func overlayFrame(_ url: URL, index: Int, half: Bool) async throws -> Img {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let input = BlockingTransfer(value: (asset, track))
        let result: Img? = try await BlockingIO.run { _ throws(CocoaError) -> Img? in
            let (asset, track) = input.value
            guard let reader = try? AVAssetReader(asset: asset) else { throw CocoaError(.fileReadCorruptFile) }
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)])
            reader.add(out)
            guard reader.startReading() else { throw CocoaError(.fileReadCorruptFile) }
            var n = 0
            while let sample = out.copyNextSampleBuffer() {
                defer { n += 1 }
                guard n == index, let b = CMSampleBufferGetImageBuffer(sample) else { continue }
                reader.cancelReading()
                return downsample(b, factor: half ? 2 : 1)
            }
            return nil
        }
        return try #require(result)
    }

    static func downsample(_ b: CVPixelBuffer, factor f: Int) -> Img? {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var px = [UInt8](repeating: 0, count: (w / f) * (h / f) * 4)
        for y in 0..<(h / f) {
            for x in 0..<(w / f) {
                for (c, src) in [2, 1, 0, 3].enumerated() {
                    var s = 0
                    for dy in 0..<f { for dx in 0..<f { s += Int(base[(y * f + dy) * row + (x * f + dx) * 4 + src]) } }
                    px[(y * (w / f) + x) * 4 + c] = UInt8((Double(s) / Double(f * f)).rounded())
                }
            }
        }
        return Img(px: px, w: w / f, h: h / f)
    }

    // MARK: gates

    struct Measured: CustomStringConvertible {
        var rampMax = 0, rampMaxAnalytic = 0, scrimMax = 0, transparentMax = 0, fringeViolations = 0
        var fringeWorst = 0, captionPixel: [Int] = []
        /// Text box: max |out − expected| (compositor error), and fringe violations already present in `expected`
        /// (the decoded overlay composited exactly; i.e. encoder ringing, not the compositor).
        var textMax = 0, fringeInExpected = 0
        var description: String {
            "ramp \(rampMax) (analytic \(rampMaxAnalytic)) scrim \(scrimMax) transparent \(transparentMax) "
                + "fringe violations \(fringeViolations) worst excursion \(fringeWorst) (in expected \(fringeInExpected)) "
                + "text max \(textMax) caption \(captionPixel)"
        }
    }

    static func measure(out: Img, base: Img, overlay: Img, full: Img, scale s: Int) -> Measured {
        var m = Measured()
        func expected(_ x: Int, _ y: Int, _ c: Int) -> Double {
            Double(overlay.at(x, y, c)) + Double(base.at(x, y, c)) * (1 - Double(overlay.at(x, y, 3)) / 255)
        }
        let rampRows = [320, 350, 380].map { $0 / s }
        for y in rampRows {
            for x in 0..<out.w {
                let a = Double(x) / Double(out.w - 1)
                for c in 0..<3 {
                    m.rampMax = max(m.rampMax, Int(abs(Double(out.at(x, y, c)) - expected(x, y, c)).rounded()))
                    let analytic = 255 * a + Double(base.at(x, y, c)) * (1 - a)
                    m.rampMaxAnalytic = max(m.rampMaxAnalytic, Int(abs(Double(out.at(x, y, c)) - analytic).rounded()))
                }
            }
        }
        for y in [1050, 1450].map({ $0 / s }) {
            for x in 0..<out.w {
                for c in 0..<3 {
                    m.scrimMax = max(m.scrimMax, Int(abs(Double(out.at(x, y, c)) - expected(x, y, c)).rounded()))
                }
            }
        }
        for y in stride(from: 800 / s, to: 950 / s, by: 3) {
            for x in 0..<out.w { for c in 0..<3 { m.transparentMax = max(m.transparentMax, abs(out.at(x, y, c) - base.at(x, y, c))) } }
        }
        // Text edges: each output pixel must lie within [min(src, dst) − 4, max(src, dst) + 4] per channel, where src
        // spans the straight colors of the opaque (A ≥ 250) full-size overlay pixels within 3 px, dst = the base.
        for y in (540 / s)..<(740 / s) {
            for x in (60 / s)..<min(out.w, 1000 / s) {
                var lo = [255, 255, 255], hi = [0, 0, 0], any = false
                for fy in max(0, y * s - 3)...min(full.h - 1, y * s + s + 2) {
                    for fx in max(0, x * s - 3)...min(full.w - 1, x * s + s + 2) where full.at(fx, fy, 3) >= 250 {
                        any = true
                        for c in 0..<3 { lo[c] = min(lo[c], full.at(fx, fy, c)); hi[c] = max(hi[c], full.at(fx, fy, c)) }
                    }
                }
                guard any else { continue }
                for c in 0..<3 {
                    let v = out.at(x, y, c), d = base.at(x, y, c), e = Int(expected(x, y, c).rounded())
                    m.textMax = max(m.textMax, abs(v - e))
                    let below = min(lo[c], d) - 4 - v, above = v - max(hi[c], d) - 4
                    if below > 0 || above > 0 { m.fringeViolations += 1; m.fringeWorst = max(m.fringeWorst, below, above) }
                    if min(lo[c], d) - 4 > e || e > max(hi[c], d) + 4 { m.fringeInExpected += 1 }
                }
            }
        }
        m.captionPixel = (0..<3).map { out.at(540 / s, 1250 / s, $0) }
        return m
    }

    @Test(arguments: [false, true])
    func alphaClipCompositesPremultipliedSourceOver(preview: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-c-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let talent = dir.appendingPathComponent("talent.mov")
        let blue = try Self.bgraBuffer { $0.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
            $0.fill(CGRect(x: 0, y: 0, width: Self.size.w, height: Self.size.h)) }
        try await Self.writeClip(talent, codec: .h264, seconds: 2, buffer: blue)
        let env = ProcessInfo.processInfo.environment["EDITDAY_SPIKE_CLIP"]
        let overlayURL = env.map { URL(fileURLWithPath: $0) } ?? dir.appendingPathComponent("overlay.mov")
        if env == nil { try await Self.syntheticOverlay(overlayURL) }

        let timeline = RenderTimeline(
            width: Self.size.w, height: Self.size.h, fps: 30,
            segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 2, outputStart: 0)],
            captions: [.init(text: "cap", start: 0, end: 2)],
            cutaways: [.init(id: "m", kind: "video", asset: "overlay.mov", outputStart: 0.5, outputEnd: 2)])
        let renderID = UUID()
        OverlayRegistry.register(WhiteCaption(), for: renderID)
        defer { OverlayRegistry.unregister(renderID) }
        let s = preview ? 2 : 1
        let built = try await CompositionBuilder.build(
            timeline: timeline, sources: ["a": talent], cutawayAssets: ["m": overlayURL],
            renderSize: CGSize(width: Self.size.w / s, height: Self.size.h / s), renderID: renderID)
        #expect(built.cutawayNotes.isEmpty, "\(built.cutawayNotes)")
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let out = Self.pixels(try await generator.image(at: CMTime(value: 30, timescale: 30)).image)
        let base = Self.pixels(try await generator.image(at: CMTime(value: 6, timescale: 30)).image)
        // Output 1.0 s = overlay 0.5 s = overlay frame 15.
        let overlay = try await Self.overlayFrame(overlayURL, index: 15, half: preview)
        let full = preview ? try await Self.overlayFrame(overlayURL, index: 15, half: false) : overlay
        #expect(out.w == Self.size.w / s && overlay.w == out.w)
        let m = Self.measure(out: out, base: base, overlay: overlay, full: full, scale: s)
        print("MotionSpike \(preview ? "c2 540x960" : "c1 1080x1920") (\(env == nil ? "synthetic" : "gradient.html")): \(m)")
        #expect(m.rampMax <= 4 && m.scrimMax <= 4, "\(m)")
        #expect(m.transparentMax <= 2, "\(m)")
        // The compositor adds nothing at text edges to what the encoder left there: none from the hardware encoder, 2 levels from the
        // software one, which macOS falls back to when the other is taken.
        #expect(m.textMax <= 2 && m.fringeViolations <= m.fringeInExpected && m.fringeWorst <= 2, "\(m)")
        // c3: the caption is drawn above the motion piece (white, not scrim-darkened).
        #expect(m.captionPixel.allSatisfy { $0 >= 250 }, "\(m)")
    }
}
