import Foundation

/// A colour grade: of one clip, or (`Project.grade`) of the whole video on top of the clips' own.
/// Every value is 0 when untouched; ranges are -1...1 except exposure (EV, -2...2) and the 0...1 detail values.
/// `GradeMath` says what each one does to a pixel.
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
    public var whites = 0.0
    public var blacks = 0.0
    /// Saturation that favours dull colours.
    public var vibrance = 0.0
    public var sharpen = 0.0
    public var denoise = 0.0
    public var vignette = 0.0
    public var lift = ColorWheel()
    public var gamma = ColorWheel()
    public var gain = ColorWheel()
    public var curves = ColorCurves()
    /// An imported LUT on top of the values above.
    public var lut: AppliedLUT?
    /// A creative look on top of everything above.
    public var look: AppliedLook?
    public var extras: [String: JSONValue] = [:]

    public init(exposure: Double = 0, contrast: Double = 0, saturation: Double = 0, temperature: Double = 0,
                tint: Double = 0, highlights: Double = 0, shadows: Double = 0) {
        self.exposure = exposure; self.contrast = contrast; self.saturation = saturation
        self.temperature = temperature; self.tint = tint; self.highlights = highlights; self.shadows = shadows
    }

    static let scalars: [WritableKeyPath<ColorAdjust, Double> & Sendable] = [
        \.exposure, \.contrast, \.saturation, \.temperature, \.tint, \.highlights, \.shadows,
        \.whites, \.blacks, \.vibrance, \.sharpen, \.denoise, \.vignette,
    ]

    public var isIdentity: Bool { !changesColor && !hasDetail }

    /// Whether any per-pixel value is set (what goes into the colour cube).
    public var changesColor: Bool {
        [exposure, contrast, saturation, temperature, tint, highlights, shadows, whites, blacks, vibrance].contains { abs($0) >= 1e-6 }
            || ![lift, gamma, gain].allSatisfy(\.isIdentity) || !curves.isIdentity || lut?.isIdentity == false || look?.isIdentity == false
    }

    /// Whether any value needs neighbouring pixels or the position in the frame.
    public var hasDetail: Bool {
        [sharpen, denoise, vignette].contains { $0 >= 1e-6 } || (look.map { $0.amount > 1e-6 && $0.grade.hasDetail } ?? false)
    }

    /// Values forced finite and into range.
    public var clamped: ColorAdjust {
        var out = self
        for key in Self.scalars { out[keyPath: key] = Self.clamp(self[keyPath: key], -1...1) }
        out.exposure = Self.clamp(exposure, -2...2)
        for key in [\ColorAdjust.sharpen, \.denoise, \.vignette] { out[keyPath: key] = Self.clamp(self[keyPath: key], 0...1) }
        out.lift = lift.clamped; out.gamma = gamma.clamped; out.gain = gain.clamped
        out.curves = curves.clamped
        out.lut = lut?.clamped
        out.look = look?.clamped
        return out
    }

    static func clamp(_ v: Double, _ range: ClosedRange<Double>) -> Double {
        v.isFinite ? min(max(v, range.lowerBound), range.upperBound) : 0
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case exposure, contrast, saturation, temperature, tint, highlights, shadows
        case whites, blacks, vibrance, sharpen, denoise, vignette, lift, gamma, gain, curves, lut, look
    }

    /// Values added after the first seven; left out of the file while untouched.
    private static let optional: [(CodingKeys, WritableKeyPath<ColorAdjust, Double> & Sendable)] = [
        (.whites, \.whites), (.blacks, \.blacks), (.vibrance, \.vibrance),
        (.sharpen, \.sharpen), (.denoise, \.denoise), (.vignette, \.vignette),
    ]
    private static let wheels: [(CodingKeys, WritableKeyPath<ColorAdjust, ColorWheel> & Sendable)] = [
        (.lift, \.lift), (.gamma, \.gamma), (.gain, \.gain),
    ]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        curves = try c.decodeIfPresent(ColorCurves.self, forKey: .curves) ?? ColorCurves()
        lut = try c.decodeIfPresent(AppliedLUT.self, forKey: .lut)
        look = try c.decodeIfPresent(AppliedLook.self, forKey: .look)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
        for (name, key) in Self.optional { self[keyPath: key] = try c.decodeIfPresent(Double.self, forKey: name) ?? 0 }
        for (name, key) in Self.wheels { self[keyPath: key] = try c.decodeIfPresent(ColorWheel.self, forKey: name) ?? ColorWheel() }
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
        for (name, key) in Self.optional where self[keyPath: key] != 0 { try c.encode(self[keyPath: key], forKey: name) }
        for (name, key) in Self.wheels where self[keyPath: key] != ColorWheel() { try c.encode(self[keyPath: key], forKey: name) }
        if curves != ColorCurves() { try c.encode(curves, forKey: .curves) }
        try c.encodeIfPresent(lut, forKey: .lut)
        try c.encodeIfPresent(look, forKey: .look)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

/// One colour wheel: a push towards `hue` (degrees, 0 = red, 120 = green, 240 = blue) by `amount` (0...1), and the
/// ring under it, `level` (-1...1).
public struct ColorWheel: Codable, Sendable, Equatable {
    public var hue: Double
    public var amount: Double
    public var level: Double

    public init(hue: Double = 0, amount: Double = 0, level: Double = 0) { self.hue = hue; self.amount = amount; self.level = level }

    public var isIdentity: Bool { abs(amount) < 1e-6 && abs(level) < 1e-6 }

    public var clamped: ColorWheel {
        guard hue.isFinite else { return ColorWheel(level: ColorAdjust.clamp(level, -1...1)) }
        let turn = hue.truncatingRemainder(dividingBy: 360)
        return ColorWheel(hue: turn < 0 ? turn + 360 : turn, amount: ColorAdjust.clamp(amount, 0...1), level: ColorAdjust.clamp(level, -1...1))
    }

    /// The push per channel: `amount` towards the hue, taken from the other channels.
    var push: (Double, Double, Double) {
        func channel(_ center: Double) -> Double { cos((hue - center) * .pi / 180) * amount }
        return (channel(0), channel(120), channel(240))
    }

    private enum CodingKeys: String, CodingKey { case hue, amount, level }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(hue: try c.decodeIfPresent(Double.self, forKey: .hue) ?? 0, amount: try c.decodeIfPresent(Double.self, forKey: .amount) ?? 0,
                  level: try c.decodeIfPresent(Double.self, forKey: .level) ?? 0)
    }
}

/// A point of a curve, both axes 0...1. Stored as `[x, y]`.
public struct CurvePoint: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }

    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        x = try c.decode(Double.self)
        y = try c.decode(Double.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x)
        try c.encode(y)
    }
}

/// Custom curves. An empty list is the straight line.
public struct ColorCurves: Codable, Sendable, Equatable {
    public var master: [CurvePoint] = []
    public var red: [CurvePoint] = []
    public var green: [CurvePoint] = []
    public var blue: [CurvePoint] = []

    public static let maxPoints = 16
    public init() {}

    public var isIdentity: Bool { [master, red, green, blue].allSatisfy(Self.isStraight) }

    /// Points on the diagonal are the straight line only from corner to corner: a curve is flat outside its ends.
    private static func isStraight(_ points: [CurvePoint]) -> Bool {
        guard let first = points.first, let last = points.last else { return true }
        return first.x < 1e-6 && last.x > 1 - 1e-6 && points.allSatisfy { abs($0.x - $0.y) < 1e-6 }
    }

    public var clamped: ColorCurves {
        var out = self
        for key in [\ColorCurves.master, \.red, \.green, \.blue] { out[keyPath: key] = Self.ordered(self[keyPath: key]) }
        return out
    }

    /// Finite points inside the square, left to right, no two at the same x; nothing when they are the straight line.
    static func ordered(_ points: [CurvePoint]) -> [CurvePoint] {
        var out: [CurvePoint] = []
        for p in points.filter({ $0.x.isFinite && $0.y.isFinite }).sorted(by: { $0.x < $1.x }).prefix(maxPoints) {
            let point = CurvePoint(ColorAdjust.clamp(p.x, 0...1), ColorAdjust.clamp(p.y, 0...1))
            if let last = out.last, point.x - last.x < 0.005 { continue }
            out.append(point)
        }
        return out.count < 2 || isStraight(out) ? [] : out
    }

    private enum CodingKeys: String, CodingKey { case master, red, green, blue }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        master = try c.decodeIfPresent([CurvePoint].self, forKey: .master) ?? []
        red = try c.decodeIfPresent([CurvePoint].self, forKey: .red) ?? []
        green = try c.decodeIfPresent([CurvePoint].self, forKey: .green) ?? []
        blue = try c.decodeIfPresent([CurvePoint].self, forKey: .blue) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !master.isEmpty { try c.encode(master, forKey: .master) }
        if !red.isEmpty { try c.encode(red, forKey: .red) }
        if !green.isEmpty { try c.encode(green, forKey: .green) }
        if !blue.isEmpty { try c.encode(blue, forKey: .blue) }
    }
}

/// A look as used in a project. Its values are copied in, so a project never depends on the look library.
public struct AppliedLook: Codable, Sendable, Equatable {
    public var name: String
    /// 0...1.
    public var amount: Double
    /// Boxed: a look is itself a grade, which may have a look under it (one saved from a graded look).
    private var boxed: [ColorAdjust]
    public var grade: ColorAdjust { boxed.first ?? ColorAdjust() }

    public init(name: String, amount: Double = 1, grade: ColorAdjust) {
        self.name = name; self.amount = amount
        boxed = [grade]
    }

    public var isIdentity: Bool { amount < 1e-6 || grade.isIdentity }
    public var clamped: AppliedLook { AppliedLook(name: name, amount: ColorAdjust.clamp(amount, 0...1), grade: grade.clamped) }

    private enum CodingKeys: String, CodingKey { case name, amount, grade }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Look", amount: try c.decodeIfPresent(Double.self, forKey: .amount) ?? 1,
                  grade: try c.decodeIfPresent(ColorAdjust.self, forKey: .grade) ?? ColorAdjust())
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(amount, forKey: .amount)
        try c.encode(grade, forKey: .grade)
    }
}
