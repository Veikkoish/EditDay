import EditDayCore
import Foundation

/// The movement most points agree on. The rest (a hand passing over, a reflection) is ignored.
enum RobustFit {
    struct Result: Sendable {
        var map: AffineMap
        /// Indices into the given points.
        var inliers: [Int]
        /// Mean distance of the inliers, pixels.
        var error: Double
    }

    /// The same movement from its surest points only: one that slid along an edge by a pixel is close enough to belong, but
    /// where few points are far apart it turns the whole picture a little.
    static func sharpened(_ fit: Result, _ from: [PicturePoint], _ to: [PicturePoint]) -> Result {
        var out = fit
        for _ in 0..<4 {
            func distance(_ i: Int) -> Double {
                let q = out.map.apply(from[i])
                return hypot(q.x - to[i].x, q.y - to[i].y)
            }
            let far = fit.inliers.map(distance), middle = far.sorted()[far.count / 2], limit = max(0.12, middle * 2)
            let kept = zip(fit.inliers, far).filter { $0.1 <= limit }.map(\.0)
            guard kept.count >= max(6, fit.inliers.count / 2),
                  let map = AffineMap.fit(kept.map { from[$0] }, kept.map { to[$0] }) else { break }
            out.map = map
        }
        return out
    }

    /// `affine` also allows a different scale per direction and shear, where that explains the points clearly better.
    static func fit(_ from: [PicturePoint], _ to: [PicturePoint], within limit: Double = 1.5, affine: Bool = false) -> Result? {
        let n = from.count
        guard n == to.count, n >= 3 else { return nil }
        func distance(_ m: AffineMap, _ i: Int) -> Double {
            let q = m.apply(from[i])
            return hypot(q.x - to[i].x, q.y - to[i].y)
        }
        // Pairs of points, always the same ones for the same input: a second run gives the same path.
        var random = SplitMix(seed: UInt64(n) &* 0x9E37_79B9)
        var best: [Int] = [], bestError = Double.infinity
        for _ in 0..<min(160, n * (n - 1)) {
            let i = Int(random.next() % UInt64(n)), j = Int(random.next() % UInt64(n))
            guard i != j, hypot(from[i].x - from[j].x, from[i].y - from[j].y) > 4,
                  let m = AffineMap.fit([from[i], from[j]], [to[i], to[j]]) else { continue }
            let near = from.indices.filter { distance(m, $0) < limit }
            guard near.count >= best.count else { continue }
            let error = near.reduce(0) { $0 + distance(m, $1) }
            if near.count > best.count || error < bestError { best = near; bestError = error }
        }
        guard best.count >= 3 else { return nil }
        func polish(_ affine: Bool, _ start: [Int]) -> Result? {
            var chosen = start, map: AffineMap?
            for _ in 0..<4 {
                guard chosen.count >= (affine ? 6 : 3),
                      let m = AffineMap.fit(chosen.map { from[$0] }, chosen.map { to[$0] }, affine: affine) else { break }
                map = m
                let next = from.indices.filter { distance(m, $0) < limit }
                if next == chosen { break }
                chosen = next
            }
            guard let map, !chosen.isEmpty else { return nil }
            return Result(map: map, inliers: chosen, error: chosen.reduce(0) { $0 + distance(map, $1) } / Double(chosen.count))
        }
        guard let plain = polish(false, best) else { return nil }
        guard affine, plain.inliers.count >= 12 || best.count >= 12, let full = polish(true, plain.inliers),
              full.inliers.count >= max(12, plain.inliers.count),
              full.inliers.count > plain.inliers.count * 5 / 4 || plain.error > 0.25 && full.error < plain.error * 0.7 else { return plain }
        return full
    }

    struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
