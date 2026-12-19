import Foundation

/// Basic per-clip picture tweaks. Every value is 0 when untouched; ranges are -1...1 except exposure (EV, -2...2).
public struct ColorAdjust: Codable, Sendable, Equatable {
    public var exposure: Double
    public var contrast: Double
    public var saturation: Double
    /// Negative = cooler (blue), positive = warmer (orange).
    public var temperature: Double
    /// Negative = green, positive = magenta.
    public var tint: Double
    public var highlights: Double
    public var shadows: Double
    public var extras: [String: JSONValue] = [:]

    public init(exposure: Double = 0, contrast: Double = 0, saturation: Double = 0, temperature: Double = 0,
                tint: Double = 0, highlights: Double = 0, shadows: Double = 0) {
        self.exposure = exposure; self.contrast = contrast; self.saturation = saturation
        self.temperature = temperature; self.tint = tint; self.highlights = highlights; self.shadows = shadows
    }

    public var isIdentity: Bool {
        [exposure, contrast, saturation, temperature, tint, highlights, shadows].allSatisfy { abs($0) < 1e-6 }
    }

    /// Values forced finite and into range.
    public var clamped: ColorAdjust {
        func c(_ v: Double, _ r: Double = 1) -> Double { v.isFinite ? min(max(v, -r), r) : 0 }
        var out = self
        out.exposure = c(exposure, 2); out.contrast = c(contrast); out.saturation = c(saturation)
        out.temperature = c(temperature); out.tint = c(tint); out.highlights = c(highlights); out.shadows = c(shadows)
        return out
    }

    /// Ballpark auto-correction from average frame statistics (all in 0...1, display-referred RGB).
    /// Gentle on purpose: aims exposure at mid-grey 0.45, a bit more contrast for flat frames,
    /// a small saturation lift, and a gray-world white balance limited to ±0.5.
    public static func auto(meanRed r: Double, meanGreen g: Double, meanBlue b: Double, lumaSpread: Double) -> ColorAdjust {
        let luma = max(0.02, 0.2126 * r + 0.7152 * g + 0.0722 * b)
        var result = ColorAdjust()
        result.exposure = min(max(log2(0.45 / luma) * 0.8, -1.5), 1.5)
        result.contrast = lumaSpread < 0.2 ? min(0.4, (0.2 - lumaSpread) * 2) : 0
        result.saturation = 0.1
        let warmth = (r - b) / max(0.05, (r + b) / 2)
        result.temperature = min(max(-warmth * 0.5, -0.5), 0.5)
        let green = (g - (r + b) / 2) / max(0.05, g)
        result.tint = min(max(green * 0.5, -0.3), 0.3)
        return result.clamped
    }

    enum CodingKeys: String, ExtrasCodingKeys { case exposure, contrast, saturation, temperature, tint, highlights, shadows }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(exposure, forKey: .exposure)
        try c.encode(contrast, forKey: .contrast)
        try c.encode(saturation, forKey: .saturation)
        try c.encode(temperature, forKey: .temperature)
        try c.encode(tint, forKey: .tint)
        try c.encode(highlights, forKey: .highlights)
        try c.encode(shadows, forKey: .shadows)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
