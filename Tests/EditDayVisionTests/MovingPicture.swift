import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
@testable import EditDayVision

/// Videos of a textured scene that moves in a known way, recorded like a phone does: turned, with a rotation flag.
enum MovingPicture {
    /// Upright size.
    static let size = CGSize(width: 360, height: 640)

    /// The scene is drawn through `map` (upright pixels, top-left origin). `cover` is a grey box in front of it.
    static func write(frames: Int, fps: Int32 = 30, turned: Bool = true, seed: UInt64 = 7, map: (Int) -> AffineMap,
                      cover: (Int) -> CGRect? = { _ in nil }) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("moving-\(UUID().uuidString).mov")
        let w = Int(size.width), h = Int(size.height), scene = scene(seed: seed)
        let coded = turned ? (w: h, h: w) : (w: w, h: h)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: coded.w, AVVideoHeightKey: coded.h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000],
        ])
        // The rotation a phone held upright writes: a quarter turn clockwise.
        if turned { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.width, ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: coded.w, kCVPixelBufferHeightKey as String: coded.h,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for n in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: coded.w, height: coded.h, bitsPerComponent: 8,
                                 bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                c.setFillColor(gray: 0.3, alpha: 1)
                c.fill(CGRect(x: 0, y: 0, width: coded.w, height: coded.h))
                // To a top-left origin in the coded frame, then from upright to coded.
                c.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: Double(coded.h)))
                if turned { c.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: Double(w))) }
                c.saveGState()
                let m = map(n)
                c.concatenate(CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: m.tx, ty: m.ty))
                for r in scene { c.setFillColor(gray: r.gray, alpha: 1); c.fill(r.rect) }
                c.restoreGState()
                if let box = cover(n) { c.setFillColor(gray: 0.55, alpha: 1); c.fill(box) }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    private struct Box { let rect: CGRect, gray: Double }

    /// Random boxes on a plain ground, reaching past the frame so that moving it shows no edge.
    private static func scene(seed: UInt64) -> [Box] {
        var random = RobustFit.SplitMix(seed: seed)
        func next(_ range: ClosedRange<Double>) -> Double {
            range.lowerBound + Double(random.next() % 10_000) / 10_000 * (range.upperBound - range.lowerBound)
        }
        return (0..<900).map { _ in
            Box(rect: CGRect(x: next(-200...560), y: next(-200...840), width: next(6...34), height: next(6...34)), gray: next(0.05...0.95))
        }
    }

    /// Turn and zoom about the middle, then move.
    static func move(x: Double, y: Double, turn: Double = 0, zoom: Double = 1) -> AffineMap {
        let cx = size.width / 2, cy = size.height / 2
        return AffineMap(tx: -cx, ty: -cy)
            .then(AffineMap(a: zoom * cos(turn), b: zoom * sin(turn), c: -zoom * sin(turn), d: zoom * cos(turn)))
            .then(AffineMap(tx: cx + x, ty: cy + y))
    }
}
