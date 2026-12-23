import EditDayCore
import Foundation

/// Finds small patches of one frame again in another (Lucas-Kanade), from a guess of how the picture moved.
enum PatchMatcher {
    static let radius = 6
    private static let side = 2 * radius + 1

    struct Match: Sendable {
        /// Index of the point it belongs to.
        let index: Int
        let position: PicturePoint
        /// How alike the two patches are, −1…1, whatever the brightness.
        let likeness: Double
    }

    /// Where `points` of `from` are in `to`. `guess` maps full-size pixels of `from` to `to`; its turn and scale also
    /// bend the patch. Points that leave the frame or do not settle are left out.
    static func match(_ points: [PicturePoint], from: GrayFrame, to: GrayFrame, guess: AffineMap, startLevel: Int = 9,
                      minLikeness: Double = 0.75) -> [Match] {
        var out = [Match?](repeating: nil, count: points.count)
        out.withUnsafeMutableBufferPointer { slots in
            let slots = Slots(base: slots)
            // Each point is on its own, so they share the processor's cores.
            DispatchQueue.concurrentPerform(iterations: points.count) { i in
                slots.base[i] = match(points[i], index: i, from: from, to: to, guess: guess, startLevel: startLevel, minLikeness: minLikeness)
            }
        }
        return out.compactMap(\.self)
    }

    /// Every iteration writes its own element.
    private struct Slots: @unchecked Sendable { let base: UnsafeMutableBufferPointer<Match?> }

    private static func match(_ p: PicturePoint, index: Int, from: GrayFrame, to: GrayFrame, guess: AffineMap, startLevel: Int,
                              minLikeness: Double) -> Match? {
        var shift = PicturePoint(x: 0, y: 0), likeness = 0.0
        let aim = guess.apply(p)
        let top = min(startLevel, from.levels.count - 1, to.levels.count - 1)
        for n in (0...top).reversed() {
            let scale = Double(1 << n)
            guard let step = settle(from.levels[n], to.levels[n],
                                    at: PicturePoint(x: GrayFrame.position(p.x, level: n), y: GrayFrame.position(p.y, level: n)),
                                    aim: PicturePoint(x: GrayFrame.position(aim.x + shift.x, level: n), y: GrayFrame.position(aim.y + shift.y, level: n)),
                                    bend: guess) else {
                // Too close to the edge for a coarse look; the finer ones may still work.
                if n == 0 { return nil }
                continue
            }
            shift.x += step.dx * scale; shift.y += step.dy * scale
            likeness = step.likeness
        }
        guard likeness >= minLikeness else { return nil }
        return Match(index: index, position: PicturePoint(x: aim.x + shift.x, y: aim.y + shift.y), likeness: likeness)
    }

    private static func settle(_ a: GrayFrame.Level, _ b: GrayFrame.Level, at p: PicturePoint, aim q: PicturePoint,
                               bend m: AffineMap) -> (dx: Double, dy: Double, likeness: Double)? {
        let r = Double(radius), reach = r * (abs(m.a) + abs(m.c)) + 1, drop = r * (abs(m.b) + abs(m.d)) + 1
        guard p.x >= r + 1, p.y >= r + 1, p.x < Double(a.width) - r - 3, p.y < Double(a.height) - r - 3, let turn = m.inverse else { return nil }
        func fits(_ x: Double, _ y: Double) -> Bool {
            x >= reach && y >= drop && x < Double(b.width) - reach - 2 && y < Double(b.height) - drop - 2
        }
        guard fits(q.x, q.y) else { return nil }
        // Plain loops over raw memory: this is the innermost work, and debug builds do not optimise anything nicer.
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: side * side * 4) { work -> (Double, Double, Double)? in
            guard let patch = work.baseAddress else { return nil }
            let n = side * side, gx = patch + n, gy = gx + n, now = gy + n
            return a.pixels.withUnsafeBufferPointer { a0 in b.pixels.withUnsafeBufferPointer { b0 -> (Double, Double, Double)? in
                guard let from = a0.baseAddress, let to = b0.baseAddress else { return nil }
                var mean: Float = 0, own2: Float = 0
                read(from, a.width, p.x, p.y, 1, 0, 0, 1, into: patch, mean: &mean)
                var skip: Float = 0
                // Slopes of the patch, turned into the directions of the target.
                read(from, a.width, p.x + 0.5, p.y, 1, 0, 0, 1, into: gx, mean: &skip)
                read(from, a.width, p.x - 0.5, p.y, 1, 0, 0, 1, into: now, mean: &skip)
                var k = 0
                while k < n { gx[k] -= now[k]; k += 1 }
                read(from, a.width, p.x, p.y + 0.5, 1, 0, 0, 1, into: gy, mean: &skip)
                read(from, a.width, p.x, p.y - 0.5, 1, 0, 0, 1, into: now, mean: &skip)
                let ia = Float(turn.a), ib = Float(turn.b), ic = Float(turn.c), id = Float(turn.d)
                var hxx: Float = 0, hxy: Float = 0, hyy: Float = 0
                k = 0
                while k < n {
                    let u = gx[k], v = gy[k] - now[k]
                    let x = ia * u + ib * v, y = ic * u + id * v
                    gx[k] = x; gy[k] = y
                    hxx += x * x; hxy += x * y; hyy += y * y
                    patch[k] -= mean; own2 += patch[k] * patch[k]
                    k += 1
                }
                let det = hxx * hyy - hxy * hxy
                guard det > 1, own2 > 1 else { return nil }
                var x = q.x, y = q.y, likeness = 0.0, round = 0
                while true {
                    var other: Float = 0, sum2: Float = 0, cross: Float = 0, sx: Float = 0, sy: Float = 0
                    read(to, b.width, x, y, m.a, m.b, m.c, m.d, into: now, mean: &other)
                    k = 0
                    while k < n {
                        let s = now[k] - other
                        sum2 += s * s; cross += s * patch[k]; sx += s * gx[k]; sy += s * gy[k]
                        k += 1
                    }
                    guard sum2 > 1 else { return nil }
                    likeness = Double(cross / (sum2 * own2).squareRoot())
                    // The same thing may have become brighter or have more contrast.
                    let gain = min(3, max(0.33, (sum2 / own2).squareRoot()))
                    var ex: Float = 0, ey: Float = 0
                    k = 0
                    while k < n { ex += patch[k] * gx[k]; ey += patch[k] * gy[k]; k += 1 }
                    ex -= sx / gain; ey -= sy / gain
                    let dx = Double((hyy * ex - hxy * ey) / det), dy = Double((hxx * ey - hxy * ex) / det)
                    // A step longer than the patch is a guess, not a measurement.
                    guard dx.isFinite, dy.isFinite, hypot(dx, dy) < r * 1.5 else { return nil }
                    round += 1
                    if hypot(dx, dy) < 0.01 || round == 15 { break }
                    x += dx; y += dy
                    guard fits(x, y), hypot(x - q.x, y - q.y) < r * 2 else { return nil }
                }
                return (x - q.x, y - q.y, likeness)
            } }
        }
    }

    /// The patch around `x`, `y` of an image, along the axes (a, b) and (c, d).
    private static func read(_ p: UnsafePointer<Float>, _ width: Int, _ x: Double, _ y: Double, _ a: Double, _ b: Double, _ c: Double,
                             _ d: Double, into out: UnsafeMutablePointer<Float>, mean: inout Float) {
        let r = Float(radius), a = Float(a), b = Float(b), c = Float(c), d = Float(d), x = Float(x), y = Float(y)
        var i = 0, v = -r, sum: Float = 0
        while v <= r {
            var u = -r
            while u <= r {
                let sx = x + a * u + c * v, sy = y + b * u + d * v
                let ix = Int(sx), iy = Int(sy), fx = sx - Float(ix), fy = sy - Float(iy)
                let at = p + (iy * width + ix), below = at + width
                let top = at[0] + (at[1] - at[0]) * fx, bottom = below[0] + (below[1] - below[0]) * fx
                let value = top + (bottom - top) * fy
                out[i] = value; sum += value
                i += 1; u += 1
            }
            v += 1
        }
        mean = sum / Float(i)
    }
}
