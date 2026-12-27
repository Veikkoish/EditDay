import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayVision
import Foundation
import Testing

/// A horizontal recording of a "speaker": a white square on black, which the stand-in detector takes for the face. What Vision
/// makes of real faces is tried in `realFootageHasAFace`, where that footage exists.
enum WideFilm {
    static let size = CGSize(width: 960, height: 540)
    static let face = 40.0

    /// Middle of the face in pixels: sits left with a little sway, walks right between 2 and 3.4 s, and stays there.
    static func place(_ t: Double) -> (x: Double, y: Double) {
        let p = min(1, max(0, (t - 2) / 1.4))
        return (250 + 420 * p * p * (3 - 2 * p) + 4 * sin(t * 7), 190 + 3 * sin(t * 5))
    }

    static func write(to url: URL, seconds: Double, turned: Bool = false, matte: Bool = false) async throws {
        try? FileManager.default.removeItem(at: url)
        // A phone held sideways writes its frames upright and says how to turn them.
        let w = Int(turned ? size.height : size.width), h = Int(turned ? size.width : size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
        ])
        if turned { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: Double(h), ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for n in 0..<Int(seconds * 30) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &made)
            let buffer = try #require(made), at = place(Double(n) / 30)
            CVPixelBufferLockBaseAddress(buffer, [])
            let c = try #require(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                           bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            // From here on in upright pixels from the top left.
            c.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: Double(h)))
            if turned { c.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: Double(h))) }
            c.setFillColor(gray: matte ? 0 : 0.35, alpha: 1)
            c.fill(CGRect(origin: .zero, size: size))
            if !matte {
                for i in 0..<16 { c.setFillColor(gray: i % 2 == 0 ? 0.5 : 0.25, alpha: 1); c.fill(CGRect(x: Double(i) * 60, y: 300, width: 60, height: 240)) }
            }
            let square = CGRect(x: at.x - face / 2, y: at.y - face / 2, width: face, height: face)
            c.setFillColor(gray: 0, alpha: 1)
            c.fill(square.insetBy(dx: -24, dy: -24))
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(square)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    /// The white square as the face; nothing when there is none.
    static let finder = FaceFinder { image in faces(in: image) }

    static func faces(in image: CGImage) -> [NormalizedRect] {
        let w = image.width, h = image.height
        var gray = [UInt8](repeating: 0, count: w * h)
        gray.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.none.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var box: (x0: Int, y0: Int, x1: Int, y1: Int)?
        for y in 0..<h {
            for x in 0..<w where gray[y * w + x] > 200 {
                box = (min(box?.x0 ?? x, x), min(box?.y0 ?? y, y), max(box?.x1 ?? x, x), max(box?.y1 ?? y, y))
            }
        }
        guard let box else { return [] }
        return [NormalizedRect(x: Double(box.x0) / Double(w), y: Double(box.y0) / Double(h),
                               width: Double(box.x1 - box.x0 + 1) / Double(w), height: Double(box.y1 - box.y0 + 1) / Double(h))]
    }
}
