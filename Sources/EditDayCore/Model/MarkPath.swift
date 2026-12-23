import Foundation

/// Where someone looked at the picture and saw the thing: its outline at one moment.
public struct MarkSeed: Codable, Sendable, Equatable {
    /// In the mark's own clock (`PictureHighlight.start`).
    public var time: Double
    public var rect: NormalizedRect
    /// Corners in order around it; nil = `rect`.
    public var points: [PicturePoint]?

    public init(time: Double, rect: NormalizedRect, points: [PicturePoint]? = nil) {
        self.time = time; self.rect = rect; self.points = points
    }

    public init(time: Double, points: [PicturePoint]) {
        self.init(time: time, rect: NormalizedRect.around(points), points: points)
    }

    /// The four corners of `rect`, or `points`.
    public var corners: [PicturePoint] { points ?? rect.corners }
}

/// How the outline of a mark moves with its subject. `keys` move the outline of the first seed.
public struct MarkPath: Codable, Sendable, Equatable {
    public struct Key: Codable, Sendable, Equatable {
        public var time: Double
        public var map: AffineMap
        /// False while the thing is hidden or out of the picture: the mark fades out.
        public var seen: Bool

        public init(time: Double, map: AffineMap, seen: Bool = true) { self.time = time; self.map = map; self.seen = seen }

        /// One line of text per moment, so a followed mark does not fill the project file: time, a b c d tx ty, seen (1/0).
        public init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer(), text = try c.decode(String.self)
            let n = text.split(separator: " ").compactMap { Double($0) }
            guard n.count == 8 else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "a path key has 8 numbers") }
            self.init(time: n[0], map: AffineMap(a: n[1], b: n[2], c: n[3], d: n[4], tx: n[5], ty: n[6]), seen: n[7] != 0)
        }

        public func encode(to encoder: any Encoder) throws {
            // The shortest text that reads back as the same number; `thinned` has already cut needless digits.
            func f(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e9 ? String(Int(v)) : "\(v)" }
            let m = map
            var c = encoder.singleValueContainer()
            try c.encode(([time, m.a, m.b, m.c, m.d, m.tx, m.ty].map(f) + [seen ? "1" : "0"]).joined(separator: " "))
        }
    }

    public var seeds: [MarkSeed]
    public var keys: [Key]

    public init(seeds: [MarkSeed], keys: [Key]) { self.seeds = seeds; self.keys = keys.sorted { $0.time < $1.time } }

    /// Seconds a mark takes to fade when its subject disappears or comes back.
    public static let fade = 0.15
    /// Past its last key a mark holds this long, then it is gone: it no longer knows where its subject is.
    static let hold = 0.1

    public var isValid: Bool {
        !seeds.isEmpty && !keys.isEmpty && seeds.allSatisfy { $0.time.isFinite && $0.rect.width > 0 && $0.rect.height > 0 }
            && keys.allSatisfy { $0.time.isFinite && abs($0.time) < 1e7 && $0.map.isFinite }
            && zip(keys, keys.dropFirst()).allSatisfy { $0.time <= $1.time }
    }

    public func map(at time: Double) -> AffineMap {
        guard let first = keys.first, let last = keys.last else { return .identity }
        if time <= first.time { return first.map }
        if time >= last.time { return last.map }
        let next = index(after: time)
        let a = keys[next - 1], b = keys[next], length = b.time - a.time
        return length > 1e-9 ? .mix(a.map, b.map, (time - a.time) / length) : b.map
    }

    /// 0…1: gone while the subject is not seen, fading just before and after.
    public func opacity(at time: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return 0 }
        let outside = max(first.time - time, time - last.time)
        if outside > Self.hold { return 0 }
        let next = index(after: min(max(time, first.time), last.time))
        let i = min(max(0, next - 1), keys.count - 1)
        guard keys[i].seen else { return 0 }
        // Only the ends of the seen stretch matter.
        var from = i, to = i
        while from > 0, keys[from - 1].seen { from -= 1 }
        while to + 1 < keys.count, keys[to + 1].seen { to += 1 }
        var out = 1.0
        if from > 0 { out = min(out, (time - keys[from].time) / Self.fade) }
        if to + 1 < keys.count { out = min(out, (keys[to + 1].time - time) / Self.fade) }
        return min(1, max(0, out))
    }

    /// Index of the first key after `time` (`keys.count` when there is none).
    private func index(after time: Double) -> Int {
        var low = 0, high = keys.count
        while low < high {
            let mid = (low + high) / 2
            if keys[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Stretches where the subject is not seen, for a report.
    public var hidden: [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = [], start: Double?
        for key in keys {
            if !key.seen { start = start ?? key.time } else if let from = start { out.append(from...max(from, key.time)); start = nil }
        }
        if let from = start, let last = keys.last { out.append(from...max(from, last.time)) }
        return out
    }

    public func shifted(by delta: Double) -> Self {
        var out = self
        for i in out.seeds.indices { out.seeds[i].time += delta }
        for i in out.keys.indices { out.keys[i].time += delta }
        return out
    }

    /// Played backwards: a moment and its mirror add up to `sum`.
    public func mirrored(around sum: Double) -> Self {
        var out = self
        for i in out.seeds.indices { out.seeds[i].time = sum - seeds[i].time }
        out.keys = keys.indices.reversed().map { i in
            // `seen` holds from a key to the next, so backwards it is the value of the key before.
            Key(time: sum - keys[i].time, map: keys[i].map, seen: i > 0 ? keys[i - 1].seen : keys[i].seen)
        }
        return out
    }

    /// Ready to save: six decimals, and without the keys the ones around them already give, to within `tolerance` of the picture for the outline's corners.
    public func thinned(tolerance: Double = 0.0006) -> Self {
        func short(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }
        let keys = keys.map { k in
            let m = k.map
            return Key(time: short(k.time), map: AffineMap(a: short(m.a), b: short(m.b), c: short(m.c), d: short(m.d),
                                                           tx: short(m.tx), ty: short(m.ty)), seen: k.seen)
        }
        guard keys.count > 2, let seed = seeds.first else { return Self(seeds: seeds, keys: keys) }
        let corners = seed.corners
        var keep = Set([0, keys.count - 1])
        for i in keys.indices.dropFirst() where keys[i].seen != keys[i - 1].seen { keep.insert(i); keep.insert(i - 1) }
        func error(_ a: Key, _ b: Key, _ k: Key) -> Double {
            let t = b.time > a.time ? (k.time - a.time) / (b.time - a.time) : 0
            let m = AffineMap.mix(a.map, b.map, t)
            return corners.map { p in
                let u = m.apply(p), v = k.map.apply(p)
                return max(abs(u.x - v.x), abs(u.y - v.y))
            }.max() ?? 0
        }
        var stack = Array(zip(keep.sorted(), keep.sorted().dropFirst()))
        while let (low, high) = stack.popLast() {
            guard high - low > 1 else { continue }
            var worst = (0.0, low)
            for i in low + 1..<high { let e = error(keys[low], keys[high], keys[i]); if e > worst.0 { worst = (e, i) } }
            guard worst.0 > tolerance else { continue }
            keep.insert(worst.1)
            stack += [(low, worst.1), (worst.1, high)]
        }
        return Self(seeds: seeds, keys: keep.sorted().map { keys[$0] })
    }
}

extension NormalizedRect {
    public var corners: [PicturePoint] {
        [.init(x: x, y: y), .init(x: maxX, y: y), .init(x: maxX, y: maxY), .init(x: x, y: maxY)]
    }

    /// The smallest rect around `points`.
    public static func around(_ points: [PicturePoint]) -> Self {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let x = xs.min(), let y = ys.min(), let right = xs.max(), let bottom = ys.max() else {
            return Self(x: 0, y: 0, width: 0, height: 0)
        }
        return Self(x: x, y: y, width: right - x, height: bottom - y)
    }
}
