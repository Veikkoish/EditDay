import Foundation

/// How each frame of a file is moved to steady it. It counts for the whole file, so splitting or trimming a clip never
/// changes how its picture is framed.
public struct SteadyPath: Sendable, Equatable {
    /// A small movement of the picture about its middle, in picture widths and radians.
    struct Move: Sendable, Equatable {
        var x = 0.0, y = 0.0, angle = 0.0, logScale = 0.0

        func scaled(_ k: Double) -> Self { Self(x: x * k, y: y * k, angle: angle * k, logScale: logScale * k) }

        func map(aspect: Double, zoom: Double) -> AffineMap {
            let s = exp(logScale), cx = 0.5, cy = aspect / 2
            return AffineMap(tx: -cx, ty: -cy)
                .then(AffineMap(a: s * cos(angle), b: s * sin(angle), c: -s * sin(angle), d: s * cos(angle), tx: x, ty: y))
                .then(AffineMap(a: zoom, d: zoom, tx: cx, ty: cy))
        }

        /// The least zoom that leaves no edge uncovered; infinite when none does.
        func neededZoom(aspect: Double) -> Double {
            guard let back = map(aspect: aspect, zoom: 1).inverse else { return .infinity }
            let middle = back.apply(PicturePoint(x: 0.5, y: aspect / 2))
            var most = 1.0
            for (dx, dy) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] {
                let to = back.apply(PicturePoint(x: 0.5 + dx, y: aspect * (0.5 + dy)))
                for (at, way, end) in [(middle.x, to.x - middle.x, 1.0), (middle.y, to.y - middle.y, aspect)] {
                    if way > 1e-12 { most = min(most, (end - at) / way) } else if way < -1e-12 { most = min(most, at / -way) }
                }
            }
            return most > 0.05 ? 1 / most : .infinity
        }
    }

    public let times: [Double]
    /// Picture fractions (top-left origin) to where they are shown.
    public let maps: [AffineMap]
    public let zoom: Double

    /// Part of the width and height that is cropped away.
    public var cropped: Double { 1 - 1 / zoom }

    /// For the frame on screen at `time`: the last one that began. Never between two frames, or the shaking would come back.
    public func map(at time: Double) -> AffineMap {
        var low = 0, high = times.count
        while low < high {
            let mid = (low + high) / 2
            if times[mid] <= time + Self.slack { low = mid + 1 } else { high = mid }
        }
        return maps.isEmpty ? .identity : maps[max(0, low - 1)]
    }

    /// Clip edges are rounded to 1/30 000 s.
    static let slack = 0.0005

    public init(_ motion: CameraMotion, _ setting: Stabilization) {
        let frames = motion.frames, aspect = motion.aspect
        guard !frames.isEmpty else { times = []; maps = []; zoom = 1; return }
        var moves = Self.corrections(motion, reach: setting.reach)
        if let hold = setting.hold { Self.hold(motion, at: hold, in: &moves) }
        let needs = moves.map { $0?.neededZoom(aspect: aspect) ?? 1 }
        // A few wild frames do not decide how much the whole clip is cropped, unless they would break a held picture.
        let sorted = needs.sorted(), usual = setting.hold == nil ? sorted[max(0, Int(Double(needs.count) * 0.97) - 1)] : sorted[needs.count - 1]
        let zoom = usual < 1.0001 ? 1 : min(setting.mostZoom, usual * 1.002)
        // How much of each correction fits; less than all is reached and left gradually.
        let fits = zip(moves, needs).map { move, need -> Double in
            guard let move else { return 0 }
            return need <= zoom ? 1 : Self.largest { move.scaled($0).neededZoom(aspect: aspect) <= zoom }
        }
        let eased = Self.eased(fits, motion)
        times = frames.map(\.time)
        self.zoom = zoom
        maps = zip(moves, eased).map { move, k in
            (move ?? Move()).scaled(k).map(aspect: aspect, zoom: zoom).scaled(x: 1, y: 1 / aspect)
        }
    }

    // MARK: - Smoothing

    /// Per frame the movement to the weighted average of its neighbours; nil where the camera was lost.
    static func corrections(_ motion: CameraMotion, reach: Double) -> [Move?] {
        let frames = motion.frames, cx = 0.5, cy = motion.aspect / 2
        // As complex numbers a movement is z ↦ m·z + t, and averages of m and t are averages of where the picture went.
        var angles = [Double](repeating: 0, count: frames.count), logs = angles
        for (i, frame) in frames.enumerated() {
            guard let m = frame.map else { continue }
            logs[i] = log(m.determinant) / 2
            var angle = atan2(m.b, m.a)
            // Without jumps at half a turn.
            if i > 0, frames[i - 1].run == frame.run, frames[i - 1].map != nil {
                angle += ((angles[i - 1] - angle) / (2 * .pi)).rounded() * 2 * .pi
            }
            angles[i] = angle
        }
        var from = 0
        return frames.indices.map { i in
            guard let own = frames[i].map else { return nil }
            while frames[from].time < frames[i].time - 2.5 * reach { from += 1 }
            var total = 0.0, a = 0.0, b = 0.0, tx = 0.0, ty = 0.0, angle = 0.0, scale = 0.0
            var j = from
            while j < frames.count, frames[j].time <= frames[i].time + 2.5 * reach {
                defer { j += 1 }
                guard frames[j].run == frames[i].run, let m = frames[j].map else { continue }
                let d = (frames[j].time - frames[i].time) / reach, w = exp(-d * d / 2)
                total += w; a += w * m.a; b += w * m.b; tx += w * m.tx; ty += w * m.ty
                angle += w * angles[j]; scale += w * logs[j]
            }
            // Where the middle of this frame is on average: back to the run's first picture, then on.
            guard let start = own.inverse?.apply(PicturePoint(x: cx, y: cy)) else { return nil }
            a /= total; b /= total
            return Move(x: a * start.x - b * start.y + tx / total - cx, y: b * start.x + a * start.y + ty / total - cy,
                        angle: angle / total - angles[i], logScale: scale / total - logs[i])
        }
    }

    /// Frames of the run around `time` go to where that frame was.
    private static func hold(_ motion: CameraMotion, at time: Double, in moves: inout [Move?]) {
        let c = PicturePoint(x: 0.5, y: motion.aspect / 2)
        guard let i = motion.frames.lastIndex(where: { $0.time <= time + slack && $0.map != nil }) ?? motion.frames.firstIndex(where: { $0.map != nil }),
              let still = motion.frames[i].map else { return }
        for (n, frame) in motion.frames.enumerated() where frame.run == motion.frames[i].run {
            guard let back = frame.map?.inverse else { continue }
            let to = back.then(still), at = to.apply(c)
            moves[n] = Move(x: at.x - c.x, y: at.y - c.y, angle: atan2(to.b, to.a), logScale: log(to.determinant) / 2)
        }
    }

    private static func largest(_ fits: (Double) -> Bool) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<20 { let mid = (low + high) / 2; if fits(mid) { low = mid } else { high = mid } }
        return low
    }

    /// The least of the neighbours, then their average: never more than fits, and no sudden changes. A hard cut is a border.
    private static func eased(_ fits: [Double], _ motion: CameraMotion, over reach: Double = 0.4) -> [Double] {
        guard fits.contains(where: { $0 < 1 }) else { return fits }
        let frames = motion.frames
        var shot = 0
        let shots = frames.indices.map { i -> Int in
            if i > 0, frames[i].run != frames[i - 1].run, frames[i].map != nil, frames[i - 1].map != nil { shot += 1 }
            return shot
        }
        func near(_ values: [Double], _ join: ([Double]) -> Double) -> [Double] {
            var from = 0, to = 0
            return frames.indices.map { i in
                while frames[from].time < frames[i].time - reach || shots[from] != shots[i] { from += 1 }
                to = max(to, i)
                while to + 1 < frames.count, frames[to + 1].time <= frames[i].time + reach, shots[to + 1] == shots[i] { to += 1 }
                return join(Array(values[from...to]))
            }
        }
        let least = near(fits) { $0.min() ?? 0 }
        return near(least) { $0.reduce(0, +) / Double($0.count) }
    }
}
