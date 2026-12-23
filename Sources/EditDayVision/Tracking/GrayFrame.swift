import Accelerate
import CoreVideo
import Foundation

/// One upright grey picture, small enough to compare quickly, with halved copies for large movements.
/// Coordinates are pixels with a top-left origin; a pixel's middle is at its whole number.
struct GrayFrame: Sendable {
    struct Level: Sendable {
        let width: Int
        let height: Int
        let pixels: [Float]
    }

    /// Seconds in the file.
    let time: Double
    let levels: [Level]
    var width: Int { levels[0].width }
    var height: Int { levels[0].height }

    static let smallestSide = 40

    init(time: Double, width: Int, height: Int, pixels: [Float], maxLevels: Int = 4) {
        self.time = time
        var levels = [Level(width: width, height: height, pixels: pixels)]
        while levels.count < maxLevels, let last = levels.last, min(last.width, last.height) / 2 >= Self.smallestSide {
            levels.append(Self.half(last))
        }
        self.levels = levels
    }

    /// Luma of a decoded frame (420v), turned upright: `quarterTurns` clockwise.
    init?(time: Double, buffer: CVPixelBuffer, quarterTurns: Int) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard w > 0, h > 0 else { return nil }
        let turned = quarterTurns % 2 != 0, outW = turned ? h : w, outH = turned ? w : h
        // Accelerate: this runs on every pixel of every frame, also in debug builds.
        var upright = [UInt8](repeating: 0, count: w * h)
        let turnedOK = upright.withUnsafeMutableBytes { out -> Bool in
            var source = vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: row)
            var target = vImage_Buffer(data: out.baseAddress, height: vImagePixelCount(outH), width: vImagePixelCount(outW), rowBytes: outW)
            // vImage counts quarter turns the other way round.
            return vImageRotate90_Planar8(&source, &target, UInt8((4 - quarterTurns % 4) % 4), 0, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
        guard turnedOK else { return nil }
        let pixels = [Float](unsafeUninitializedCapacity: w * h) { out, count in
            if let target = out.baseAddress { vDSP_vfltu8(upright, 1, target, 1, vDSP_Length(w * h)) }
            count = w * h
        }
        self.init(time: time, width: outW, height: outH, pixels: pixels)
    }

    /// Half the size: each pixel is the mean of four.
    private static func half(_ level: Level) -> Level {
        let w = level.width / 2, h = level.height / 2
        let pixels = [Float](unsafeUninitializedCapacity: w * h) { out, count in
            level.pixels.withUnsafeBufferPointer { src in
                guard let from = src.baseAddress, let target = out.baseAddress else { return }
                var row = [Float](repeating: 0, count: level.width), quarter: Float = 0.25
                for y in 0..<h {
                    let top = from + 2 * y * level.width, line = target + y * w
                    vDSP_vadd(top, 1, top + level.width, 1, &row, 1, vDSP_Length(level.width))
                    row.withUnsafeBufferPointer { sums in
                        guard let sums = sums.baseAddress else { return }
                        vDSP_vasm(sums, 2, sums + 1, 2, &quarter, line, 1, vDSP_Length(w))
                    }
                }
            }
            count = w * h
        }
        return Level(width: w, height: h, pixels: pixels)
    }

    /// Full-size pixel position on level `n`: halving puts two pixels into one, so middles shift by half a pixel.
    static func position(_ v: Double, level n: Int) -> Double {
        let scale = Double(1 << n)
        return (v + 0.5) / scale - 0.5
    }
}
