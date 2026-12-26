import EditDayCore
import Foundation

/// Points that can be recognised again: places where the picture changes in two directions.
enum CornerPoints {
    /// The strongest corners for which `inside` holds, at least `spacing` pixels apart, strongest first. `roundness` above 0
    /// leaves out points on a straight edge, which can slide along it (weaker over stronger direction).
    static func find(in level: GrayFrame.Level, count: Int, spacing: Int, roundness: Float = 0, inside: (Double, Double) -> Bool) -> [PicturePoint] {
        let w = level.width, h = level.height, margin = 6, window = 2
        guard w > 2 * margin + 2, h > 2 * margin + 2, count > 0 else { return [] }
        // Sums of gradient products as running totals, so each window is four look-ups.
        var xx = [Float](repeating: 0, count: w * h), xy = xx, yy = xx
        level.pixels.withUnsafeBufferPointer { p in
            xx.withUnsafeMutableBufferPointer { xx in xy.withUnsafeMutableBufferPointer { xy in yy.withUnsafeMutableBufferPointer { yy in
                for y in 1..<h - 1 {
                    for x in 1..<w - 1 {
                        let i = y * w + x
                        let gx = (p[i + 1] - p[i - 1]) * 0.5, gy = (p[i + w] - p[i - w]) * 0.5
                        xx[i] = gx * gx; xy[i] = gx * gy; yy[i] = gy * gy
                    }
                }
            } } }
        }
        struct Candidate { let x: Int, y: Int, score: Float }
        var found: [Candidate] = []
        for y in stride(from: margin, to: h - margin, by: 2) {
            for x in stride(from: margin, to: w - margin, by: 2) where inside(Double(x), Double(y)) {
                var a: Float = 0, b: Float = 0, c: Float = 0
                for v in y - window...y + window {
                    for u in x - window...x + window { let i = v * w + u; a += xx[i]; b += xy[i]; c += yy[i] }
                }
                // The weaker of the two directions.
                let score = (a + c) / 2 - (((a - c) / 2) * ((a - c) / 2) + b * b).squareRoot()
                if score > 60, score >= roundness * (a + c - score) { found.append(Candidate(x: x, y: y, score: score)) }
            }
        }
        guard let best = found.map(\.score).max() else { return [] }
        found.removeAll { $0.score < best * 0.004 }
        found.sort { ($0.score, $1.y, $1.x) > ($1.score, $0.y, $0.x) }
        var taken = Set<Int>(), out: [PicturePoint] = []
        let cell = max(1, spacing), across = w / cell + 1
        for c in found {
            let cx = c.x / cell, cy = c.y / cell
            let near = (cy - 1...cy + 1).contains { v in (cx - 1...cx + 1).contains { taken.contains(v * across + $0) } }
            if near { continue }
            taken.insert(cy * across + cx)
            out.append(PicturePoint(x: Double(c.x), y: Double(c.y)))
            if out.count == count { break }
        }
        return out
    }
}
