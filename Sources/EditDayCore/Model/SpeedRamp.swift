import Foundation

/// Speed that changes inside a V1 clip. Points in source seconds say how many times the clip's own speed it plays there; between
/// two points it changes smoothly, before the first and after the last it stays. The times belong to the footage, so trimming and
/// splitting change nothing about it.
///
/// What is played is a map of short stretches of constant speed, made here from the points alone. Picture, sound, words and marks
/// all read this one map, so nothing can drift apart, and each part of a divided clip reads the same one.
public struct SpeedRamp: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        /// Source seconds.
        public var time: Double
        /// Times the clip's own speed.
        public var speed: Double
        public init(time: Double, speed: Double) { self.time = time; self.speed = speed }
    }

    public static let speeds = 0.25...8.0
    public static let maxPoints = 40
    /// Source seconds a stretch lasts at most, unless a change is very long. The place is then right to 2 ms, far below a frame.
    static let step = 0.1
    static let maxSteps = 400

    public let points: [Point]
    public let extras: [String: JSONValue]
    /// Where the stretches meet: source seconds, and how long everything from the first point to there lasts at speed 1.
    let knots: [(source: Double, played: Double)]

    public init(_ points: [Point], extras: [String: JSONValue] = [:]) {
        self.points = points.sorted { $0.time < $1.time }
        self.extras = extras
        knots = Self.isValid(self.points) ? Self.knots(self.points) : []
    }

    /// An invalid one is kept in the file and not played.
    public var isValid: Bool { !knots.isEmpty }

    public static func == (a: Self, b: Self) -> Bool { a.points == b.points && a.extras == b.extras }

    private static func isValid(_ points: [Point]) -> Bool {
        (1...maxPoints).contains(points.count) && points.allSatisfy { $0.time.isFinite && $0.speed.isFinite && speeds.contains($0.speed) }
            && zip(points, points.dropFirst()).allSatisfy { $1.time - $0.time > 0.001 }
    }

    private static func knots(_ points: [Point]) -> [(source: Double, played: Double)] {
        var out = [(source: points[0].time, played: 0.0)], played = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            let length = b.time - a.time
            let count = a.speed == b.speed ? 1 : min(maxSteps, max(1, Int((length / step).rounded(.up))))
            func slowness(_ u: Double) -> Double { 1 / (a.speed + (b.speed - a.speed) * u * u * (3 - 2 * u)) }
            for i in 1...count {
                let from = Double(i - 1) / Double(count), to = Double(i) / Double(count)
                played += (slowness(from) + 4 * slowness((from + to) / 2) + slowness(to)) / 6 * (to - from) * length
                out.append((i == count ? b.time : a.time + to * length, played))
            }
        }
        return out
    }

    /// How long the footage from the first point to `source` lasts at speed 1; negative before it.
    func played(to source: Double) -> Double {
        guard let first = knots.first, let last = knots.last else { return source }
        if source <= first.source { return (source - first.source) / points[0].speed }
        if source >= last.source { return last.played + (source - last.source) / points[points.count - 1].speed }
        let i = Self.last(knots.count) { knots[$0].source <= source }, (a, b) = (knots[i], knots[i + 1])
        return a.played + (source - a.source) * (b.played - a.played) / (b.source - a.source)
    }

    /// The other way around.
    func source(at played: Double) -> Double {
        guard let first = knots.first, let last = knots.last else { return played }
        if played <= 0 { return first.source + played * points[0].speed }
        if played >= last.played { return last.source + (played - last.played) * points[points.count - 1].speed }
        let i = Self.last(knots.count) { knots[$0].played <= played }, (a, b) = (knots[i], knots[i + 1])
        return a.source + (played - a.played) * (b.source - a.source) / (b.played - a.played)
    }

    /// The last of `count` indices for which `holds`, which it does from 0 on. Never the very last index.
    private static func last(_ count: Int, _ holds: (Int) -> Bool) -> Int {
        var low = 0, high = max(0, count - 2)
        while low < high {
            let middle = (low + high + 1) / 2
            if holds(middle) { low = middle } else { high = middle - 1 }
        }
        return low
    }

    // MARK: - Coding

    enum CodingKeys: String, ExtrasCodingKeys { case points }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decodeIfPresent([Point].self, forKey: .points) ?? [], extras: try decoder.decodeExtras(excluding: CodingKeys.knownNames))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(points, forKey: .points)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
