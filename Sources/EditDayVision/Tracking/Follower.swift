import EditDayCore
import Foundation

/// Follows a set of points from the frame they were chosen in. Pixels of the small frames.
struct Follower: Sendable {
    struct Fit: Sendable {
        /// From the starting frame to this one.
        var map: AffineMap
        /// Part of the points found again.
        var confidence: Double
    }

    /// The frame points are compared with, and how the picture had moved by then.
    private var reference: GrayFrame
    private var referenceMap = AffineMap.identity
    private(set) var points: [PicturePoint]
    private var last: GrayFrame
    /// Where it was when last found.
    private(set) var map = AffineMap.identity
    private var missed = 0
    /// Chooses new points in a frame that looks too different from the reference, given the movement so far.
    private let renew: @Sendable (GrayFrame, AffineMap) -> [PicturePoint]
    /// Points that merely left the picture are replaced too (a camera that pans on and on).
    private let renewsWhenFew: Bool
    /// Allows shear and uneven scale, for a flat thing seen from another angle.
    private let affine: Bool

    init(start: GrayFrame, points: [PicturePoint], renewsWhenFew: Bool, affine: Bool = true,
         renew: @escaping @Sendable (GrayFrame, AffineMap) -> [PicturePoint]) {
        reference = start; last = start
        self.points = points; self.renew = renew; self.renewsWhenFew = renewsWhenFew; self.affine = affine
    }

    /// Finds the points in `frame`. `expected` are places to look first, best one first; `accepts` can refuse a find.
    mutating func step(to frame: GrayFrame, expected: [AffineMap] = [], accepts: (Fit) -> Bool = { _ in true }) -> Fit? {
        defer { last = frame }
        guard let back = referenceMap.inverse else { return nil }
        let fewest = max(4, min(8, points.count / 2))
        func look(_ guess: AffineMap, startLevel: Int) -> (Fit, AffineMap)? {
            let found = PatchMatcher.match(points, from: reference, to: frame, guess: back.then(guess), startLevel: startLevel)
            let from = found.map { points[$0.index] }, to = found.map(\.position)
            guard let fit = RobustFit.fit(from, to, affine: affine).map({ affine ? $0 : RobustFit.sharpened($0, from, to) }),
                  fit.inliers.count >= fewest, Double(fit.inliers.count) >= 0.12 * Double(points.count),
                  (0.1...10).contains(fit.map.determinant) else { return nil }
            let out = Fit(map: referenceMap.then(fit.map), confidence: Double(fit.inliers.count) / Double(points.count))
            return accepts(out) ? (out, fit.map) : nil
        }
        var best: (Fit, AffineMap)?
        for guess in expected + [map] {
            guard let found = look(guess, startLevel: 2) else { continue }
            if found.0.confidence > best?.0.confidence ?? 0 { best = found }
            if found.0.confidence > 0.6 { break }
        }
        // It moved further than that since the last frame: see how, and look there.
        if best?.0.confidence ?? 0 < 0.35, missed == 0, let nudged = nudged(in: frame), let found = look(nudged, startLevel: 1),
           found.0.confidence > best?.0.confidence ?? 0 { best = found }
        guard let (fit, moved) = best else { missed += 1; return nil }
        missed = 0
        map = fit.map
        renewIfNeeded(frame, moved: moved, confidence: fit.confidence)
        return fit
    }

    private func nudged(in frame: GrayFrame) -> AffineMap? {
        guard let back = referenceMap.inverse else { return nil }
        let seen = points.map { back.then(map).apply($0) }
        let found = PatchMatcher.match(seen, from: last, to: frame, guess: .identity, minLikeness: 0.6)
        return RobustFit.fit(found.map { seen[$0.index] }, found.map(\.position), within: 2).map { map.then($0.map) }
    }

    /// A very different size or angle makes the old patches useless: go on from this frame, while it is still certain.
    private mutating func renewIfNeeded(_ frame: GrayFrame, moved m: AffineMap, confidence: Double) {
        let size = abs(m.determinant).squareRoot(), turn = abs(atan2(m.b, m.a))
        let changed = size > 1.35 || size < 0.74 || turn > 0.35 || confidence < 0.5 && (size > 1.2 || size < 0.83 || turn > 0.2)
        // Low confidence with an unchanged size is something in front: keep what is known of the thing.
        guard changed || renewsWhenFew && confidence < 0.4, confidence > 0.2 else { return }
        let fresh = renew(frame, map)
        guard fresh.count >= max(12, points.count / 2) else { return }
        points = fresh; reference = frame; referenceMap = map
    }
}
