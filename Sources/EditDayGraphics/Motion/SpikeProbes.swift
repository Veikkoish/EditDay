import Foundation

/// Decoders for the spike pages' probes (layout documented in the fixture HTML files).
enum SpikeProbes {
    /// Frame index from the 4×3 grid of 48 px blocks at (24, 24): mean luma of the inner 24×24 > 127 is a 1.
    static func barcode(_ v: PixelView) -> Int {
        var n = 0
        for i in 0..<12 {
            let x = 24 + (i % 4) * 48 + 12, y = 24 + (i / 4) * 48 + 12
            let m = v.mean(x: x, y: y, w: 24, h: 24)
            if (m[0] + m[1] + m[2]) / 3 > 127 { n |= 1 << i }
        }
        return n
    }

    /// Left edge of the green square on row 216 (first pixel with G > 127, R and B < 100), or -1.
    static func cssLeft(_ v: PixelView) -> Int {
        for x in 0..<min(v.width, 260) {
            let p = v.rgba(x, 216)
            if p.g > 127, p.r < 100, p.b < 100 { return x }
        }
        return -1
    }

    /// Count of pixels on row `y` from x = 16 matching `match`.
    static func run(_ v: PixelView, y: Int, _ match: ((r: Int, g: Int, b: Int, a: Int)) -> Bool) -> Int {
        var count = 0
        for x in 16..<min(v.width, 266) where match(v.rgba(x, y)) { count += 1 }
        return count
    }

    static func check(_ v: PixelView, frame n: Int, fps: Double, into result: inout BarcodeCheck) {
        result.frames += 1
        let code = barcode(v)
        if code == n % 4096 { result.barcodeOK += 1 }
        let expected = 16 + 40 * Double(n) / fps
        let left = cssLeft(v)
        let err = abs(Double(left) - expected)
        result.cssMaxError = max(result.cssMaxError, err)
        if err <= 1 { result.cssOK += 1 }
        let canvas = run(v, y: 248) { $0.r > 127 && $0.g < 100 && $0.b < 100 }
        if canvas == n { result.canvasOK += 1 }
        let perf = run(v, y: 272) { $0.b > 127 && $0.r < 100 && $0.g < 100 }
        let date = run(v, y: 292) { $0.r > 127 && $0.b > 127 && $0.g < 100 }
        let raf = run(v, y: 312) { $0.g > 127 && $0.b > 127 && $0.r < 100 }
        if perf == n, date == n, raf == n { result.clockOK += 1 }
        if result.firstFailure == nil, code != n % 4096 || err > 1 || canvas != n || perf != n || date != n || raf != n {
            result.firstFailure = "frame \(n): barcode \(code) css \(left) (want \(expected)) canvas \(canvas) "
                + "perf \(perf) date \(date) raf \(raf)"
        }
    }

    /// Mean RGBA of the inner 50×50 of each `alpha.html` patch.
    static func patches(_ v: PixelView) -> AlphaPatches {
        AlphaPatches(patches: (0..<5).map { v.mean(x: 65, y: 40 + $0 * 120 + 25, w: 50, h: 50) })
    }

    /// Max per-channel difference between two equally sized frames.
    static func maxDiff(_ a: PixelView, _ b: PixelView) -> Int {
        var d = 0
        for y in 0..<min(a.height, b.height) {
            let pa = a.base.advanced(by: y * a.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            let pb = b.base.advanced(by: y * b.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            if memcmp(pa, pb, min(a.width, b.width) * 4) == 0 { continue }
            for i in 0..<(min(a.width, b.width) * 4) { d = max(d, abs(Int(pa[i]) - Int(pb[i]))) }
        }
        return d
    }
}
