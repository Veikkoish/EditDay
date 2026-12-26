import Foundation

public struct PicturePoint: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    /// `[x, y]`, short enough to type and to read.
    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        x = try c.decode(Double.self); y = try c.decode(Double.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x); try c.encode(y)
    }
}

/// Moves, turns, scales and shears points: `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`.
public struct AffineMap: Sendable, Equatable {
    public var a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double

    public init(a: Double = 1, b: Double = 0, c: Double = 0, d: Double = 1, tx: Double = 0, ty: Double = 0) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public static let identity = Self()

    public func apply(_ p: PicturePoint) -> PicturePoint {
        PicturePoint(x: a * p.x + c * p.y + tx, y: b * p.x + d * p.y + ty)
    }

    /// First `self`, then `next`.
    public func then(_ n: Self) -> Self {
        Self(a: n.a * a + n.c * b, b: n.b * a + n.d * b, c: n.a * c + n.c * d, d: n.b * c + n.d * d,
             tx: n.a * tx + n.c * ty + n.tx, ty: n.b * tx + n.d * ty + n.ty)
    }

    public var determinant: Double { a * d - b * c }

    public var inverse: Self? {
        let det = determinant
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        let ia = d / det, ib = -b / det, ic = -c / det, id = a / det
        return Self(a: ia, b: ib, c: ic, d: id, tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
    }

    /// The same movement for points measured in other units: `p·(width, height)` of the units this one uses.
    /// Pixels to picture fractions: `scaled(x: 1 / width, y: 1 / height)`.
    public func scaled(x: Double, y: Double) -> Self {
        Self(a: a, b: b * y / x, c: c * x / y, d: d, tx: tx * x, ty: ty * y)
    }

    public static func mix(_ p: Self, _ q: Self, _ t: Double) -> Self {
        func m(_ u: Double, _ v: Double) -> Double { u + (v - u) * t }
        return Self(a: m(p.a, q.a), b: m(p.b, q.b), c: m(p.c, q.c), d: m(p.d, q.d), tx: m(p.tx, q.tx), ty: m(p.ty, q.ty))
    }

    /// The same movement for points given as fractions of `part` instead of the whole picture.
    public func within(_ part: NormalizedRect) -> Self {
        let whole = Self(a: part.width, d: part.height, tx: part.x, ty: part.y)
        return whole.inverse.map { whole.then(self).then($0) } ?? self
    }

    public var isFinite: Bool { [a, b, c, d, tx, ty].allSatisfy(\.isFinite) }

    /// The best similarity (move, turn, even scale) or, with `affine`, the best full map between two lists of points.
    public static func fit(_ from: [PicturePoint], _ to: [PicturePoint], affine: Bool = false) -> Self? {
        let n = Double(from.count)
        guard from.count == to.count, from.count >= (affine ? 3 : 1) else { return nil }
        let mx = from.reduce(0) { $0 + $1.x } / n, my = from.reduce(0) { $0 + $1.y } / n
        let ux = to.reduce(0) { $0 + $1.x } / n, uy = to.reduce(0) { $0 + $1.y } / n
        var sxx = 0.0, sxy = 0.0, syy = 0.0, pxu = 0.0, pyu = 0.0, pxv = 0.0, pyv = 0.0
        for (p, q) in zip(from, to) {
            let x = p.x - mx, y = p.y - my, u = q.x - ux, v = q.y - uy
            sxx += x * x; sxy += x * y; syy += y * y
            pxu += x * u; pyu += y * u; pxv += x * v; pyv += y * v
        }
        var out: Self
        if affine {
            let det = sxx * syy - sxy * sxy
            guard det > 1e-9 * max(1e-12, (sxx + syy) * (sxx + syy)) else { return nil }
            out = Self(a: (pxu * syy - pyu * sxy) / det, b: (pxv * syy - pyv * sxy) / det,
                       c: (pyu * sxx - pxu * sxy) / det, d: (pyv * sxx - pxv * sxy) / det)
        } else {
            let total = sxx + syy
            // One point (or points on one spot) only moves.
            let r = total > 1e-12 ? (pxu + pyv) / total : 1, s = total > 1e-12 ? (pxv - pyu) / total : 0
            out = Self(a: r, b: s, c: -s, d: r)
        }
        out.tx = ux - out.a * mx - out.c * my
        out.ty = uy - out.b * mx - out.d * my
        return out.isFinite ? out : nil
    }
}
