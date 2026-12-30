import Foundation

/// How an overlay comes in or goes out. Fading is separate (`ClipFades`) and goes together with any of these.
/// An unknown kind (from a newer version) is kept and drawn as none.
public enum OverlayAnimationKind: OpenStringEnum {
    /// From outside the canvas to its place.
    case slide
    /// Grows the last bit while it fades in, a touch too large for a moment.
    case pop
    /// Grows from nothing.
    case scale
    /// Letter by letter. Only the text of a text card comes in like this: its page draws it (`TextCard.typing`), and the overlay itself
    /// stays where it is.
    case type
    case unknown(String)

    /// Those that move the overlay.
    public static let moving: [OverlayAnimationKind] = [.slide, .pop, .scale]
    public static let known: [OverlayAnimationKind] = moving + [.type]

    public init(rawValue: String) { self = Self.known.first { $0.rawValue == rawValue } ?? .unknown(rawValue) }

    public var rawValue: String {
        switch self {
        case .slide: "slide"
        case .pop: "pop"
        case .scale: "scale"
        case .type: "type"
        case .unknown(let value): value
        }
    }

    public var isKnown: Bool { if case .unknown = self { false } else { true } }
    public var hasDirection: Bool { self == .slide }
    public var defaultSeconds: Double {
        switch self {
        case .pop: 0.3
        case .type: 1.5
        default: 0.4
        }
    }
    /// Typing a sentence takes longer than any movement should.
    public var range: ClosedRange<Double> { self == .type ? 0.1...8 : OverlayAnimation.range }

    public var title: String {
        switch self {
        case .slide: "Slide"
        case .pop: "Pop"
        case .scale: "Scale"
        case .type: "Type"
        case .unknown(let value): value
        }
    }
}

/// The two ends of an overlay.
public enum OverlayEnd: String, CaseIterable, Sendable {
    case `in`, out
    /// Up from below and back down, so that a card low in the picture does not cross all of it.
    public var defaultDirection: TransitionDirection { self == .in ? .up : .down }
}

/// One end's animation. Its length counts from the end of the clip as shown, like a fade. Unknown JSON fields are kept in `extras`.
public struct OverlayAnimation: Codable, Sendable, Equatable {
    public var kind: OverlayAnimationKind
    /// Wanted length. A short clip shares its time between both ends (`OverlayMotion`).
    public var seconds: Double
    /// The way it moves, for `slide`. Nil = up when it comes in, down when it goes out.
    public var direction: String?
    public var extras: [String: JSONValue]

    /// How long a movement lasts; typing has its own (`OverlayAnimationKind.range`).
    public static let range = 0.1...2.0

    public init(_ kind: OverlayAnimationKind = .slide, seconds: Double? = nil, direction: TransitionDirection? = nil,
                extras: [String: JSONValue] = [:]) {
        self.kind = kind; self.seconds = seconds ?? kind.defaultSeconds
        self.direction = direction?.rawValue; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case kind, seconds, direction }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(OverlayAnimationKind.self, forKey: .kind) ?? .slide
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds) ?? kind.defaultSeconds
        direction = try c.decodeIfPresent(String.self, forKey: .direction)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(seconds, forKey: .seconds)
        try c.encodeIfPresent(direction, forKey: .direction)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    /// Whether anything of it is drawn.
    public var isDrawn: Bool { kind.isKnown && seconds.isFinite && seconds > 0 }

    public func way(_ end: OverlayEnd) -> TransitionDirection {
        direction.flatMap(TransitionDirection.init) ?? end.defaultDirection
    }
}

/// A change of some settings; the others stay, or are the kind's own.
public struct OverlayAnimationChange: Sendable, Equatable {
    public var kind: OverlayAnimationKind?
    public var seconds: Double?
    public var direction: TransitionDirection?

    public init(kind: OverlayAnimationKind? = nil, seconds: Double? = nil, direction: TransitionDirection? = nil) {
        self.kind = kind; self.seconds = seconds; self.direction = direction
    }

    public func applied(to old: OverlayAnimation?) -> OverlayAnimation {
        var out = old ?? OverlayAnimation(kind ?? .slide)
        if let kind, kind != out.kind {
            // A length that was never chosen follows the kind.
            if out.seconds == out.kind.defaultSeconds { out.seconds = kind.defaultSeconds }
            out.kind = kind
            if !kind.hasDirection { out.direction = nil }
            out.seconds = min(kind.range.upperBound, max(kind.range.lowerBound, out.seconds))
        }
        if let seconds { out.seconds = seconds }
        if let direction { out.direction = direction.rawValue }
        return out
    }
}

public extension Cutaway {
    subscript(animation end: OverlayEnd) -> OverlayAnimation? {
        get { end == .in ? animateIn : animateOut }
        set { if end == .in { animateIn = newValue } else { animateOut = newValue } }
    }
}

/// What the animations do to an overlay at one moment, on top of its own place, size and opacity.
public struct OverlayLook: Equatable, Sendable {
    /// Canvas fractions; positive y is down.
    public var x = 0.0, y = 0.0
    /// About the middle of the overlay.
    public var scale = 1.0
    public var opacity = 1.0

    public init(x: Double = 0, y: Double = 0, scale: Double = 1, opacity: Double = 1) {
        self.x = x; self.y = y; self.scale = scale; self.opacity = opacity
    }

    /// Nothing is moved: drawn as without animations, to the pixel.
    public static let rest = OverlayLook()
}

/// Both animations of one overlay. A function of time alone, so every frame rate shows the same movement.
public struct OverlayMotion: Equatable, Sendable {
    public var animateIn: OverlayAnimation?
    public var animateOut: OverlayAnimation?

    public init(in animateIn: OverlayAnimation? = nil, out animateOut: OverlayAnimation? = nil) {
        self.animateIn = animateIn; self.animateOut = animateOut
    }

    public var isDrawn: Bool { animateIn?.isDrawn == true || animateOut?.isDrawn == true }

    /// The lengths as drawn: when both do not fit in the clip, they share it in proportion.
    public func seconds(duration: Double) -> (in: Double, out: Double) {
        guard duration.isFinite, duration > 0 else { return (0, 0) }
        func wanted(_ a: OverlayAnimation?) -> Double { a.flatMap { $0.isDrawn ? min($0.seconds, $0.kind.range.upperBound) : nil } ?? 0 }
        let first = wanted(animateIn), last = wanted(animateOut), factor = min(1, duration / max(first + last, 1e-9))
        return (first * factor, last * factor)
    }

    /// `time`: since the overlay appeared. `resting`: where it is without animations, in canvas fractions. `part`: what it is seen
    /// in, its part of a split screen or the whole canvas; it slides in from the edge of that.
    public func look(at time: Double, duration: Double, resting: NormalizedRect, in part: NormalizedRect = .full) -> OverlayLook {
        guard time.isFinite else { return .rest }
        let length = seconds(duration: duration), left = duration - time
        // Media times are rounded, so the very end of an animation counts as rest.
        let slack = 1e-4
        if let animateIn, time < length.in - slack {
            return Self.look(animateIn, .in, shown: time / length.in, resting: resting, part)
        }
        if let animateOut, left < length.out - slack {
            return Self.look(animateOut, .out, shown: left / length.out, resting: resting, part)
        }
        return .rest
    }

    static let popFrom = 0.8

    /// `shown`: 0 = not there yet (or gone), 1 = at rest. Going out is coming in, backwards.
    static func look(_ animation: OverlayAnimation, _ end: OverlayEnd, shown: Double, resting r: NormalizedRect, _ part: NormalizedRect = .full) -> OverlayLook {
        let x = min(1, max(0, shown)), away = (1 - x) * (1 - x) * (1 - x)
        switch animation.kind {
        case .slide:
            // Just outside its part on the side it comes from or goes to.
            let way = animation.way(end), fromAfter = (way == .left || way == .up) == (end == .in)
            switch way {
            case .left, .right: return OverlayLook(x: away * (fromAfter ? max(0, part.maxX - r.x) : min(0, part.x - r.maxX)))
            case .up, .down: return OverlayLook(y: away * (fromAfter ? max(0, part.maxY - r.y) : min(0, part.y - r.maxY)))
            }
        case .pop:
            // The usual "back" curve goes a tenth past its goal: 2 % of the overlay's size.
            let c = 1.70158, back = 1 - (c + 1) * away + c * (1 - x) * (1 - x)
            return OverlayLook(scale: popFrom + (1 - popFrom) * back, opacity: TransitionLook.ease(x / 0.5))
        case .scale: return OverlayLook(scale: 1 - away)
        case .type, .unknown: return .rest
        }
    }
}
