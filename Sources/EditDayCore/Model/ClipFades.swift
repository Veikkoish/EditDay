import Foundation

/// Linear fades in seconds, measured from the original clip's boundaries.
public struct ClipFades: Codable, Sendable, Equatable {
    public var fadeIn: Double
    public var fadeOut: Double

    public var extras: [String: JSONValue] = [:]

    public init(fadeIn: Double = 0, fadeOut: Double = 0) {
        self.fadeIn = fadeIn; self.fadeOut = fadeOut
    }

    public var isValid: Bool {
        fadeIn.isFinite && fadeOut.isFinite && (0...10).contains(fadeIn) && (0...10).contains(fadeOut)
    }

    /// Short clips share their available duration proportionally between the two fades.
    public func normalized(duration: Double) -> Self {
        guard isValid, duration.isFinite, duration > 0 else { return Self() }
        let total = fadeIn + fadeOut
        guard total > duration else { return self }
        let factor = duration / total
        return Self(fadeIn: fadeIn * factor, fadeOut: fadeOut * factor)
    }

    public func gain(at time: Double, duration: Double) -> Double {
        guard time.isFinite, duration.isFinite, duration > 0 else { return 1 }
        let fades = normalized(duration: duration)
        let t = min(duration, max(0, time))
        let inGain = fades.fadeIn > 0 ? min(1, t / fades.fadeIn) : 1
        let outGain = fades.fadeOut > 0 ? min(1, (duration - t) / fades.fadeOut) : 1
        return max(0, min(inGain, outGain))
    }

    /// The fades of the two halves of a split clip: it still fades only where it starts and ends, not at the cut.
    public var halves: (left: Self?, right: Self?) {
        var left = self, right = self
        left.fadeOut = 0
        right.fadeIn = 0
        return (fadeIn > 0 ? left : nil, fadeOut > 0 ? right : nil)
    }

    enum CodingKeys: String, ExtrasCodingKeys { case fadeIn, fadeOut }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fadeIn = try c.decode(Double.self, forKey: .fadeIn)
        fadeOut = try c.decode(Double.self, forKey: .fadeOut)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fadeIn, forKey: .fadeIn)
        try c.encode(fadeOut, forKey: .fadeOut)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
