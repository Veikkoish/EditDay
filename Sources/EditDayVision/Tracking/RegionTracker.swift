import EditDayCore
import Foundation

/// Follows a thing through a video from the moments someone pointed it out.
public protocol RegionTracking: Sendable {
    func track(url: URL, range: ClosedRange<Double>, seeds: [RegionSeed],
               progress: (@Sendable (Double) -> Void)?) async throws(VisionError) -> RegionTrack
}

/// The outline of the thing in the file's second `time`, in fractions of the upright frame (top-left origin).
public struct RegionSeed: Sendable, Equatable {
    public var time: Double
    public var corners: [PicturePoint]
    public init(time: Double, corners: [PicturePoint]) { self.time = time; self.corners = corners }
}

public struct RegionTrack: Sendable, Equatable {
    public struct Sample: Sendable, Equatable {
        /// Seconds in the file.
        public var time: Double
        /// Moves the first seed's outline to where it is now, in picture fractions.
        public var map: AffineMap
        public var seen: Bool
        /// Part of the points found again, 0…1.
        public var confidence: Double
        public init(time: Double, map: AffineMap, seen: Bool, confidence: Double) {
            self.time = time; self.map = map; self.seen = seen; self.confidence = confidence
        }
    }
    public var samples: [Sample]
    /// The thing itself had too little to recognise, so what surrounds it was followed too.
    public var usedSurroundings: Bool
    public init(samples: [Sample], usedSurroundings: Bool) { self.samples = samples; self.usedSurroundings = usedSurroundings }
}

/// Every frame is compared with the frame it was pointed out in (not only with the one before), so small errors do not
/// add up and the thing is found again after something passed in front of it. All on this Mac.
public struct RegionTracker: RegionTracking {
    public init() {}
    static let chunk = 1.5
    static let points = 90

    public func track(url: URL, range: ClosedRange<Double>, seeds: [RegionSeed],
                      progress: (@Sendable (Double) -> Void)? = nil) async throws(VisionError) -> RegionTrack {
        let video = GrayVideo(url: url), info = try await video.info()
        let seeds = seeds.sorted { $0.time < $1.time }
        guard let first = seeds.first, let last = seeds.last, seeds.allSatisfy({ $0.corners.count >= 3 }) else {
            throw .failed(message: "nothing to follow")
        }
        let low = max(info.range.lowerBound, min(range.lowerBound, first.time))
        let high = min(info.range.upperBound, max(range.upperBound, last.time))
        guard high > low else { throw .failed(message: "the clip has no frames there") }
        var spans: [(from: Int, to: ClosedRange<Double>, forward: Bool)] = [(0, low...max(low, first.time), false)]
        for i in seeds.indices {
            let end = i + 1 < seeds.count ? seeds[i + 1].time : high
            spans.append((i, seeds[i].time...max(seeds[i].time, end), true))
            if i + 1 < seeds.count { spans.append((i + 1, seeds[i].time...max(seeds[i].time, end), false)) }
        }
        let total = spans.reduce(0) { $0 + $1.to.upperBound - $1.to.lowerBound }
        // Corner n of every outline is the same corner of the thing, wherever the agent began to count.
        var corners = seeds.map(\.corners)
        var done = 0.0, runs: [[RegionTrack.Sample]] = [], surroundings = false
        for span in spans {
            let before = done
            let run = try await follow(seeds[span.from], through: span.to, forward: span.forward, video: video, info: info) { part in
                progress?(min(1, (before + part) / max(total, 1e-6)))
            }
            done += span.to.upperBound - span.to.lowerBound
            surroundings = surroundings || run.widened
            // Seen from the first seed's outline.
            let start = Self.between(first.corners, corners[span.from])
            if span.forward, span.from + 1 < seeds.count {
                let carried = run.samples.last.map { s in corners[span.from].map(s.map.apply) } ?? corners[span.from]
                corners[span.from + 1] = Self.matched(corners[span.from + 1], to: carried)
            }
            runs.append(run.samples.map { s in var s = s; s.map = start.then(s.map); return s })
        }
        var samples = runs[0].reversed().map { $0 }
        for i in seeds.indices {
            let ahead = runs[1 + 2 * i]
            guard i + 1 < seeds.count else { samples += ahead; break }
            samples += Self.blend(ahead, runs[2 + 2 * i].reversed(), over: seeds[i].time...seeds[i + 1].time)
        }
        var out: [RegionTrack.Sample] = []
        for s in samples where out.last.map({ s.time > $0.time + 1e-4 }) ?? true { out.append(s) }
        guard !out.isEmpty else { throw .failed(message: "no frames could be decoded") }
        return RegionTrack(samples: out, usedSurroundings: surroundings)
    }

    /// `corners` counted from the corner and in the direction that lies closest to `other`, both seen from their middles.
    static func matched(_ corners: [PicturePoint], to other: [PicturePoint]) -> [PicturePoint] {
        let n = corners.count
        guard n == other.count, n > 2 else { return corners }
        func middle(_ p: [PicturePoint]) -> PicturePoint {
            PicturePoint(x: p.map(\.x).reduce(0, +) / Double(n), y: p.map(\.y).reduce(0, +) / Double(n))
        }
        let c = middle(corners), o = middle(other)
        var best = corners, least = Double.infinity
        for list in [corners, corners.reversed()] {
            for shift in 0..<n {
                let turned = Array(list[shift...] + list[..<shift])
                let far = zip(turned, other).reduce(0) { $0 + pow($1.0.x - c.x - $1.1.x + o.x, 2) + pow($1.0.y - c.y - $1.1.y + o.y, 2) }
                if far < least - 1e-12 { (best, least) = (turned, far) }
            }
        }
        return best
    }

    /// The outline of one seed as a movement of another's. Outlines with other corner counts are compared by their boxes.
    static func between(_ a: [PicturePoint], _ b: [PicturePoint]) -> AffineMap {
        guard a != b else { return .identity }
        let (p, q) = a.count == b.count ? (a, b) : (NormalizedRect.around(a).corners, NormalizedRect.around(b).corners)
        return AffineMap.fit(p, q, affine: true) ?? .identity
    }

    /// Two runs that meet: each counts more near the moment it started from, and alone where the other lost it.
    static func blend(_ a: [RegionTrack.Sample], _ b: [RegionTrack.Sample], over span: ClosedRange<Double>) -> [RegionTrack.Sample] {
        let length = max(1e-6, span.upperBound - span.lowerBound)
        let other = Dictionary(b.map { (Int(($0.time * 10_000).rounded()), $0) }, uniquingKeysWith: { x, _ in x })
        return a.map { s in
            guard let o = other[Int((s.time * 10_000).rounded())] else { return s }
            if s.seen != o.seen { return s.seen ? s : o }
            let t = min(1, max(0, (s.time - span.lowerBound) / length))
            return RegionTrack.Sample(time: s.time, map: .mix(s.map, o.map, t), seen: s.seen, confidence: s.confidence * (1 - t) + o.confidence * t)
        }
    }

    // MARK: - One direction from one seed

    private func follow(_ seed: RegionSeed, through span: ClosedRange<Double>, forward: Bool, video: GrayVideo, info: GrayVideo.Info,
                        progress: @escaping @Sendable (Double) -> Void) async throws(VisionError) -> (samples: [RegionTrack.Sample], widened: Bool) {
        let frame = 1 / info.fps
        // The frame shown at the seed's time is the last one that began before it.
        let near = try await video.frames(max(0, seed.time - 3 * frame)...(seed.time + 3 * frame), info: info)
        guard let start = near.last(where: { $0.time <= seed.time + 1e-3 }) ?? near.first else {
            throw .failed(message: "no frame at \(seed.time) s")
        }
        let w = Double(start.width), h = Double(start.height)
        var run = Run(start: start, corners: seed.corners.map { PicturePoint(x: $0.x * w - 0.5, y: $0.y * h - 0.5) })
        guard run.canFollow else { throw .failed(message: "there is nothing to recognise there") }
        // Pixel middles are at whole numbers: half a pixel to and from fractions.
        func fractions(_ m: AffineMap) -> AffineMap {
            AffineMap(tx: -0.5, ty: -0.5).then(m).then(AffineMap(tx: 0.5, ty: 0.5)).scaled(x: 1 / w, y: 1 / h)
        }
        var out = [RegionTrack.Sample(time: start.time, map: .identity, seen: true, confidence: 1)]
        var at = forward ? start.time : span.upperBound
        while forward ? at < span.upperBound - 1e-4 : at > span.lowerBound + 1e-4 {
            if Task.isCancelled { throw .failed(message: "cancelled") }
            let part = forward ? at...min(span.upperBound, at + Self.chunk) : max(span.lowerBound, at - Self.chunk)...at
            let frames = try await video.frames(part, info: info)
            let edge = out.last?.time ?? start.time
            let next = forward ? frames.filter { $0.time > edge + 1e-4 } : frames.reversed().filter { $0.time < edge - 1e-4 }
            let state = run
            let (after, samples) = await BlockingIO.run { () -> (Run, [(Double, Run.Step)]) in
                var state = state, steps: [(Double, Run.Step)] = []
                for frame in next { steps.append((frame.time, state.step(to: frame))) }
                return (state, steps)
            }
            run = after
            out += samples.map { RegionTrack.Sample(time: $0.0, map: fractions($0.1.map), seen: $0.1.seen, confidence: $0.1.confidence) }
            at = forward ? part.upperBound : part.lowerBound
            progress(forward ? at - span.lowerBound : span.upperBound - at)
        }
        return (out, run.widened)
    }
}
