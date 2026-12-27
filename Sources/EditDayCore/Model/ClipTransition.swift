import Foundation

/// How one main clip gives way to the next. An unknown kind (from a newer version) is kept and drawn as a plain cut.
public enum TransitionKind: OpenStringEnum {
    /// The next picture fades in over the last one.
    case dissolve
    /// To one colour and out of it again.
    case dip
    /// The next picture pushes the last one out.
    case slide
    /// Both pictures move closer and back while one fades into the other.
    case zoom
    /// A fast slide, blurred along its way.
    case whip
    case unknown(String)

    public static let known: [TransitionKind] = [.dissolve, .dip, .slide, .zoom, .whip]

    public init(rawValue: String) { self = Self.known.first { $0.rawValue == rawValue } ?? .unknown(rawValue) }

    public var rawValue: String {
        switch self {
        case .dissolve: "dissolve"
        case .dip: "dip"
        case .slide: "slide"
        case .zoom: "zoom"
        case .whip: "whip"
        case .unknown(let value): value
        }
    }

    public var isKnown: Bool { if case .unknown = self { false } else { true } }
    public var hasDirection: Bool { self == .slide || self == .whip }
    public var hasColor: Bool { self == .dip }
    /// False when only one of the two clips is ever seen.
    public var showsBothClips: Bool { isKnown && self != .dip }
    public var defaultSeconds: Double { self == .whip ? 0.4 : self == .dip ? 0.6 : 0.5 }

    public var title: String {
        switch self {
        case .dissolve: "Dissolve"
        case .dip: "Dip to Color"
        case .slide: "Slide"
        case .zoom: "Zoom"
        case .whip: "Whip Blur"
        case .unknown(let value): value
        }
    }
}

/// The way both pictures move. Unknown values move left.
public enum TransitionDirection: String, CaseIterable, Sendable { case left, right, up, down }

/// The transition INTO a clip from the one before it. Drawn over the join: nothing on the timeline moves.
/// Unknown JSON fields are kept in `extras`.
public struct ClipTransition: Codable, Sendable, Equatable {
    public var kind: TransitionKind
    /// Wanted length, centred on the join. What is drawn is at most what fits (`RenderTimeline.joins`).
    public var seconds: Double
    /// `#RRGGBB`, for `dip`. Nil = black.
    public var color: String?
    /// For `slide` and `whip`. Nil = left.
    public var direction: String?
    public var extras: [String: JSONValue]

    public static let range = 0.1...2.0
    public static let defaultColor = "#000000"

    public init(_ kind: TransitionKind = .dissolve, seconds: Double? = nil, color: String? = nil,
                direction: TransitionDirection? = nil, extras: [String: JSONValue] = [:]) {
        self.kind = kind; self.seconds = seconds ?? kind.defaultSeconds
        self.color = color; self.direction = direction?.rawValue; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case kind, seconds, color, direction }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(TransitionKind.self, forKey: .kind) ?? .dissolve
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds) ?? kind.defaultSeconds
        color = try c.decodeIfPresent(String.self, forKey: .color)
        direction = try c.decodeIfPresent(String.self, forKey: .direction)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(seconds, forKey: .seconds)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(direction, forKey: .direction)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    public var way: TransitionDirection { direction.flatMap(TransitionDirection.init) ?? .left }

    /// 0…1 each. Black when there is no valid colour.
    public var rgb: (red: Double, green: Double, blue: Double) {
        guard let color, Self.isColor(color), let value = UInt32(color.dropFirst(), radix: 16) else { return (0, 0, 0) }
        return (Double(value >> 16 & 255) / 255, Double(value >> 8 & 255) / 255, Double(value & 255) / 255)
    }

    public static func isColor(_ text: String) -> Bool {
        text.first == "#" && text.utf8.count == 7 && text.dropFirst().allSatisfy(\.isHexDigit)
    }
}

/// How far along a transition is, for drawing it. Eased, never past its goal, and a function of time alone.
public struct TransitionLook: Equatable, Sendable {
    /// Share of the clip that comes in, 0…1.
    public var mix = 0.0
    /// How much the colour covers, 0…1.
    public var cover = 0.0
    /// How far both pictures have moved, in frames of the video, 0…1.
    public var shift = 0.0
    /// Enlargement of both pictures.
    public var zoom = 1.0
    /// Radius of the blur along the way, as a part of the video's width (or height, when it goes up or down).
    public var blur = 0.0

    static let mostZoom = 1.25, mostBlur = 0.06

    /// `x`: 0 at the start of the transition, 0.5 at the join, 1 at its end.
    public init(_ kind: TransitionKind, at x: Double) {
        let x = min(1, max(0, x)), near = 2 * min(x, 1 - x)
        switch kind {
        case .dissolve: mix = Self.ease(x)
        case .dip:
            cover = Self.ease(near)
            mix = x < 0.5 ? 0 : 1
        case .slide: shift = Self.ease(x)
        case .zoom:
            zoom = 1 + (Self.mostZoom - 1) * Self.ease(near)
            // Both are equally large at any moment, so a face stays on itself while the takes change.
            mix = Self.ease((x - 0.3) / 0.4)
        case .whip:
            shift = x < 0.5 ? 4 * x * x * x : 1 - 4 * (1 - x) * (1 - x) * (1 - x)
            blur = Self.mostBlur * near * near
        case .unknown: mix = x < 0.5 ? 0 : 1
        }
    }

    static func ease(_ x: Double) -> Double {
        let x = min(1, max(0, x))
        return x * x * (3 - 2 * x)
    }
}
