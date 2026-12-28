import CoreGraphics
import CoreImage
import EditDayCore
import Foundation

/// The strokes of picture highlights as points in picture units (top-left origin, y down, so growing angles go
/// clockwise), then mapped to the canvas. Strokes are drawn in canvas pixels: their width ignores the zoom.
enum HighlightRaster {
    static let cornerPart = 0.15

    /// Everything a raster depends on; equal keys draw equal pixels.
    struct Key: Equatable {
        var shape: PictureHighlight.Shape
        var rect: NormalizedRect
        var color: String
        var lineWidth: Double
        var drawn: Double
        var placement: PicturePlacement
        var points: [PicturePoint]? = nil
        var round = false
        /// Canvas pixels over which a spotlight's edge goes from dark to clear.
        var softness: Double = 0
        var dim = PictureHighlight.defaultDim
        /// Moves the outline, in picture fractions.
        var map = AffineMap.identity
    }

    /// The mark's pixels and where they go on the canvas (CI space, whole pixels). Nil when nothing shows.
    static func draw(_ key: Key, rgb: (Double, Double, Double)) -> CIImage? {
        guard key.drawn > 0, key.placement.isDrawable else { return nil }
        let spotlight = key.shape == .spotlight
        let points = canvasPoints(key)
        guard points.count > 1, let path = path(points, closed: spotlight) else { return nil }
        let box = key.placement.box.integral
        let bounds = spotlight ? box
            : path.boundingBoxOfPath.insetBy(dx: -key.lineWidth / 2 - 1, dy: -key.lineWidth / 2 - 1).integral
                .intersection(box)
        guard !bounds.isNull, bounds.width >= 1, bounds.height >= 1,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        // A soft edge has no detail, and a followed spotlight is drawn anew in every frame: a quarter of the size will do.
        let part = spotlight && key.softness > 8 ? 0.25 : 1
        guard let context = CGContext(data: nil, width: Int((bounds.width * part).rounded(.up)), height: Int((bounds.height * part).rounded(.up)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.scaleBy(x: part, y: part)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        if spotlight {
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: key.dim)
            context.addRect(bounds)
            context.addPath(path)
            context.fillPath(using: .evenOdd)
        } else {
            context.setStrokeColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
            context.setLineWidth(key.lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(path)
            context.strokePath()
        }
        guard let image = context.makeImage() else { return nil }
        var layer = CIImage(cgImage: image)
        if spotlight, key.softness > 0 {
            // The blur's reach is about three radii to each side.
            layer = layer.clampedToExtent().applyingGaussianBlur(sigma: key.softness * part / 3).cropped(to: layer.extent)
        }
        if part != 1 {
            layer = layer.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 1 / part, y: 1 / part))
                .cropped(to: CGRect(origin: .zero, size: bounds.size))
        }
        return layer.transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
    }

    static func path(_ points: [CGPoint], closed: Bool) -> CGPath? {
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let path = CGMutablePath()
        path.addLines(between: points)
        if closed { path.closeSubpath() }
        return path
    }

    /// The drawn part of the mark in canvas pixels (CI space).
    static func canvasPoints(_ key: Key) -> [CGPoint] {
        let size = key.placement.pictureSize
        let rect = CGRect(x: key.rect.x * size.width, y: key.rect.y * size.height,
                          width: key.rect.width * size.width, height: key.rect.height * size.height)
        let corners = key.points?.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        let outline: [CGPoint] = if let corners, corners.count > 2, key.shape != .underline {
            // Many points are a traced edge already.
            key.shape == .ellipse || key.round || corners.count > 24 ? spline(corners, scale: key.placement.scale, overlap: key.shape != .spotlight)
                : polygon(corners, scale: key.placement.scale, overlap: key.shape != .spotlight)
        } else { switch key.shape {
        case .ellipse: ellipse(rect, scale: key.placement.scale)
        case .box: box(rect, scale: key.placement.scale, overlap: true)
        case .spotlight: key.round ? ellipse(rect, scale: key.placement.scale, pen: false) : box(rect, scale: key.placement.scale, overlap: false)
        case .underline: [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
        } }
        let m = key.map.scaled(x: size.width, y: size.height)
        let toCanvas = CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: m.tx, ty: m.ty)
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
            .concatenating(key.placement.transform)
        return prefix(outline, fraction: key.drawn).map { $0.applying(toCanvas) }
    }

    /// Clockwise from the upper left, a little past a full turn and drifting outwards, so the ends meet like a
    /// pen's instead of closing perfectly.
    static func ellipse(_ rect: CGRect, scale: Double, pen: Bool = true) -> [CGPoint] {
        let start = -0.75 * Double.pi, sweep = 2 * Double.pi * (pen ? 1.04 : 1)
        let n = steps(radius: max(rect.width, rect.height) / 2 * scale, turn: sweep)
        return (0...n).map { i in
            let t = Double(i) / Double(n), angle = start + sweep * t, grow = pen ? 0.985 + 0.03 * t : 1
            return CGPoint(x: rect.midX + rect.width / 2 * grow * cos(angle),
                           y: rect.midY + rect.height / 2 * grow * sin(angle))
        }
    }

    /// Rounded rectangle, clockwise from the left end of its top edge.
    static func box(_ rect: CGRect, scale: Double, overlap: Bool) -> [CGPoint] {
        let r = min(rect.width, rect.height) * cornerPart
        let n = steps(radius: r * scale, turn: .pi / 2)
        let first = CGPoint(x: rect.minX + r, y: rect.minY)
        let corners = [(rect.maxX - r, rect.minY + r), (rect.maxX - r, rect.maxY - r),
                       (rect.minX + r, rect.maxY - r), (rect.minX + r, rect.minY + r)]
        var points = [first]
        for (q, center) in corners.enumerated() {
            for i in 0...n {
                let angle = -Double.pi / 2 + (Double(q) + Double(i) / Double(n)) * .pi / 2
                points.append(CGPoint(x: center.0 + r * cos(angle), y: center.1 + r * sin(angle)))
            }
        }
        if overlap { points.append(CGPoint(x: first.x + (rect.width - 2 * r) * 0.1, y: first.y)) }
        return points
    }

    /// The outline through `corners` with softened corners, from the middle of its first side.
    static func polygon(_ corners: [CGPoint], scale: Double, overlap: Bool) -> [CGPoint] {
        let n = corners.count
        func side(_ i: Int) -> Double { hypot(corners[(i + 1) % n].x - corners[i % n].x, corners[(i + 1) % n].y - corners[i % n].y) }
        let shortest = corners.indices.map(side).min() ?? 0, radius = shortest * cornerPart
        func along(_ a: CGPoint, _ b: CGPoint, _ d: Double) -> CGPoint {
            let length = hypot(b.x - a.x, b.y - a.y), t = length > 0 ? d / length : 0
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        let first = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
        var points = [first]
        let pieces = steps(radius: radius * scale, turn: .pi / 2)
        for i in 1...n {
            let before = corners[i - 1], corner = corners[i % n], after = corners[(i + 1) % n]
            let from = along(corner, before, radius), to = along(corner, after, radius)
            for k in 0...pieces {
                let t = Double(k) / Double(pieces), u = 1 - t
                points.append(CGPoint(x: u * u * from.x + 2 * u * t * corner.x + t * t * to.x, y: u * u * from.y + 2 * u * t * corner.y + t * t * to.y))
            }
        }
        points.append(first)
        if overlap { points.append(along(first, corners[1], side(0) * 0.1)) }
        return points
    }

    /// A smooth closed curve through `corners`.
    static func spline(_ corners: [CGPoint], scale: Double, overlap: Bool) -> [CGPoint] {
        let n = corners.count, size = corners.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        let pieces = max(2, steps(radius: max(size.width, size.height) / 2 * scale, turn: 2 * .pi) / n)
        var points: [CGPoint] = []
        for i in 0..<n {
            let p0 = corners[(i + n - 1) % n], p1 = corners[i], p2 = corners[(i + 1) % n], p3 = corners[(i + 2) % n]
            func at(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ t: Double) -> Double {
                0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - a - 3 * c + d) * t * t * t)
            }
            for k in 0..<pieces {
                let t = Double(k) / Double(pieces)
                points.append(CGPoint(x: at(p0.x, p1.x, p2.x, p3.x, t), y: at(p0.y, p1.y, p2.y, p3.y, t)))
            }
        }
        let extra = overlap ? max(1, points.count / 25) : 0
        return points + points.prefix(1 + extra)
    }

    /// Enough straight pieces to stay within about a tenth of a pixel of the curve.
    private static func steps(radius: Double, turn: Double) -> Int {
        let full = min(720, max(48, 7 * max(0, radius).squareRoot()))
        return max(4, Int((full * turn / (2 * .pi)).rounded(.up)))
    }

    /// The first `fraction` of a polyline by length.
    static func prefix(_ points: [CGPoint], fraction: Double) -> [CGPoint] {
        guard fraction < 1, let first = points.first else { return points }
        guard fraction > 0 else { return [] }
        let lengths = zip(points, points.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        var left = lengths.reduce(0, +) * fraction
        var result = [first]
        for (i, length) in lengths.enumerated() {
            let a = points[i], b = points[i + 1]
            if length >= left {
                let t = length > 0 ? left / length : 0
                result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                return result
            }
            left -= length
            result.append(b)
        }
        return result
    }
}

extension EditDayCompositor {
    struct MarkKey: Hashable {
        let renderID: UUID
        let clip: String
        let mark: String
    }

    struct MarkRaster {
        let key: HighlightRaster.Key
        let image: CIImage?
    }

    /// The mark at one moment. Fading and a spotlight's fade-in only change its opacity, so the raster is reused
    /// whenever the stroke is finished and the camera rests.
    func markLayer(_ mark: PictureHighlight, state shown: (drawn: Double, opacity: Double), map: AffineMap, key: MarkKey,
                   placement: PicturePlacement, canvas: CGSize) -> CIImage? {
        guard let rgb = mark.rgb else { return nil }
        let spotlight = mark.shape == .spotlight
        let opacity = shown.opacity * (spotlight ? shown.drawn : 1)
        guard opacity > 0 else { return nil }
        let want = HighlightRaster.Key(shape: mark.shape, rect: mark.rect, color: mark.color,
                                       lineWidth: mark.width * canvas.shorterSide, drawn: spotlight ? 1 : shown.drawn,
                                       placement: placement, points: mark.points, round: mark.round == true,
                                       softness: spotlight ? (mark.soft ?? 0) * canvas.shorterSide : 0,
                                       dim: mark.dim ?? PictureHighlight.defaultDim, map: map)
        let image: CIImage?
        if let last = state.withLock({ $0.marks[key] }), last.key == want {
            image = last.image
        } else {
            image = HighlightRaster.draw(want, rgb: rgb)
            state.withLock { s in
                if s.marks.count >= 16, s.marks[key] == nil { s.marks.removeAll() }
                s.marks[key] = MarkRaster(key: want, image: image)
            }
        }
        guard opacity < 1 else { return image }
        return image?.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity),
        ])
    }
}
