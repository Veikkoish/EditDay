import Foundation

/// How a picture measures, in display-referred Rec.709 (0...1). Averages over a few frames of a clip.
public struct FrameMeasure: Codable, Sendable, Equatable {
    /// Luma at the 2nd, 50th and 98th percentile.
    public var black: Double
    public var mid: Double
    public var white: Double
    /// Share of pixels stuck at the ends.
    public var crushed: Double
    public var clipped: Double
    /// Mean of (max − min) over the channels.
    public var saturation: Double
    /// Average of the near-grey midtones; what white balance is judged by.
    public var neutral: [Double]
    /// Share of the picture those near-greys cover. Below `minNeutral` the cast is a guess.
    public var neutralShare: Double

    public static let minNeutral = 0.05

    /// Red over blue and green over the two, in log2; 0 is neutral.
    public var warmth: Double { log2(max(neutral[0], 0.01) / max(neutral[2], 0.01)) }
    public var greenness: Double { log2(max(neutral[1], 0.01) / max((neutral[0] + neutral[2]) / 2, 0.01)) }

    /// Measures `rgba` (8 bits, 4 per pixel). Nil when empty.
    public init?(rgba: [UInt8]) {
        let count = rgba.count / 4
        guard count > 0 else { return nil }
        var histogram = [Int](repeating: 0, count: 256)
        var spread = 0.0, sum = [0.0, 0.0, 0.0], greys = 0, crushed = 0, clipped = 0
        for i in 0..<count {
            let r = Double(rgba[i * 4]) / 255, g = Double(rgba[i * 4 + 1]) / 255, b = Double(rgba[i * 4 + 2]) / 255
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b, top = max(r, g, b), bottom = min(r, g, b)
            histogram[min(255, Int(y * 255))] += 1
            spread += top - bottom
            if y <= 0.012 { crushed += 1 }
            if top >= 0.992 { clipped += 1 }
            if y > 0.15, y < 0.92, top - bottom < 0.22 * top { sum[0] += r; sum[1] += g; sum[2] += b; greys += 1 }
        }
        func percentile(_ p: Double) -> Double {
            var left = Int(Double(count) * p)
            for (level, n) in histogram.enumerated() { left -= n; if left < 0 { return Double(level) / 255 } }
            return 1
        }
        black = percentile(0.02); mid = percentile(0.5); white = percentile(0.98)
        self.crushed = Double(crushed) / Double(count); self.clipped = Double(clipped) / Double(count)
        saturation = spread / Double(count)
        neutral = greys > 0 ? sum.map { $0 / Double(greys) } : [0.5, 0.5, 0.5]
        neutralShare = Double(greys) / Double(count)
    }

    /// The average of several frames.
    public static func average(_ all: [FrameMeasure]) -> FrameMeasure? {
        guard var out = all.first else { return nil }
        let n = Double(all.count)
        func mean(_ key: KeyPath<FrameMeasure, Double>) -> Double { all.reduce(0) { $0 + $1[keyPath: key] } / n }
        out.black = mean(\.black); out.mid = mean(\.mid); out.white = mean(\.white)
        out.crushed = mean(\.crushed); out.clipped = mean(\.clipped); out.saturation = mean(\.saturation)
        out.neutralShare = mean(\.neutralShare)
        let weight = all.reduce(0) { $0 + $1.neutralShare }
        if weight > 0 { out.neutral = (0..<3).map { c in all.reduce(0) { $0 + $1.neutral[c] * $1.neutralShare } / weight } }
        return out
    }

    /// What stands out, in a few words each.
    public var warnings: [String] {
        var out: [String] = []
        if mid < 0.27 { out.append("dark") } else if mid > 0.62 { out.append("bright") }
        if white - black < 0.55 { out.append("flat") }
        if clipped > 0.03 { out.append("highlights clipped \(Int((clipped * 100).rounded()))%") }
        if crushed > 0.05 { out.append("blacks crushed \(Int((crushed * 100).rounded()))%") }
        if neutralShare >= Self.minNeutral {
            if warmth > 0.14 { out.append("warm cast") } else if warmth < -0.14 { out.append("blue cast") }
            if greenness > 0.06 { out.append("green cast") } else if greenness < -0.06 { out.append("magenta cast") }
        }
        return out
    }
}

/// Corrections worked out from measurements. They only touch exposure, balance and tone, so wheels, curves and looks stay.
public enum GradeAuto {
    /// Where the picture should end up. Anything inside a range is fine as it is: a bright wall behind a well-lit face
    /// or a warm room is not a mistake.
    public struct Goal: Sendable, Equatable {
        public var mid: ClosedRange<Double>, warmth: ClosedRange<Double>, greenness: ClosedRange<Double>
        /// How far to go there; `auto` stops short so mood survives, a match goes all the way.
        public var pull: Double
        public static let balanced = Goal(mid: 0.38...0.6, warmth: -0.06...0.12, greenness: -0.03...0.03, pull: 0.7)
        public static func match(_ m: FrameMeasure) -> Goal { Goal(mid: m.mid...m.mid, warmth: m.warmth...m.warmth, greenness: m.greenness...m.greenness, pull: 1) }
    }

    /// The values a correction sets.
    private static let fields: [WritableKeyPath<ColorAdjust, Double> & Sendable] = [
        \.exposure, \.contrast, \.highlights, \.shadows, \.whites, \.blacks, \.vibrance, \.temperature, \.tint,
    ]

    /// `grade` with the correction of `other`; the rest of it stays.
    public static func taking(_ other: ColorAdjust, into grade: ColorAdjust) -> ColorAdjust {
        var out = grade
        for field in fields { out[keyPath: field] = other[keyPath: field] }
        return out
    }

    /// `grade` with its correction replaced by one measured from the ungraded picture.
    public static func correct(_ grade: ColorAdjust, measured m: FrameMeasure, goal: Goal = .balanced) -> ColorAdjust {
        var out = grade
        // Exposure is an encoded gain of 2^(EV/2.2), see GradeMath.
        func nearest(_ v: Double, _ range: ClosedRange<Double>) -> Double { min(max(v, range.lowerBound), range.upperBound) }
        let wanted = 2.2 * log2(nearest(m.mid, goal.mid) / max(m.mid, 0.03)) * goal.pull
        out.exposure = round(min(max(wanted, -1.2), 1.4))
        let gain = pow(2, out.exposure / 2.2), white = min(1, m.white * gain), black = m.black * gain
        out.whites = white < 0.88 ? round(min(0.5, (0.88 - white) * 2.5)) : 0
        out.highlights = m.white * gain > 0.97 || m.clipped > 0.02 ? -0.2 : 0
        out.blacks = black > 0.07 ? round(-min(0.35, (black - 0.07) * 3)) : 0
        out.shadows = m.crushed > 0.05 || m.black < 0.02 && m.mid < 0.3 ? 0.15 : 0
        out.contrast = white - black < 0.6 ? round(min(0.25, (0.6 - (white - black)) * 0.8)) : 0
        out.vibrance = m.saturation < 0.2 ? 0.12 : 0
        // A cast needs enough grey to be seen; a scene of one colour is left alone.
        let sure = goal.pull == 1 || m.neutralShare >= FrameMeasure.minNeutral
        out.temperature = sure ? round(min(max((nearest(m.warmth, goal.warmth) - m.warmth) * goal.pull / 0.5, -0.4), 0.4)) : 0
        out.tint = sure ? round(min(max((m.greenness - nearest(m.greenness, goal.greenness)) * goal.pull / 0.18, -0.3), 0.3)) : 0
        return out.clamped
    }

    private static func round(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}
