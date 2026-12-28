import Foundation

/// How an overlay with a side as its placement shares the picture with the speaker. Unknown JSON fields are kept in `extras`.
public struct SplitSettings: Codable, Sendable, Equatable {
    /// The overlay's part of the height (top, bottom) or width (left, right); the speaker has the rest.
    public var share: Double
    /// Room between the two, as a part of the same side. It shows the layout's background color.
    public var gap: Double
    public var extras: [String: JSONValue]

    public static let shares = 0.2...0.8
    public static let gaps = 0.0...0.05

    public init(share: Double = 0.5, gap: Double = 0, extras: [String: JSONValue] = [:]) {
        self.share = share; self.gap = gap; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case share, gap }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        share = try c.decodeIfPresent(Double.self, forKey: .share) ?? 0.5
        gap = try c.decodeIfPresent(Double.self, forKey: .gap) ?? 0
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(share, forKey: .share)
        if gap != 0 { try c.encode(gap, forKey: .gap) }
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    public var isValid: Bool { Self.shares.contains(share) && Self.gaps.contains(gap) }
}

/// The side an overlay takes in a split screen.
public enum SplitSide: String, Codable, CaseIterable, Sendable {
    case top, bottom, left, right

    public var isStacked: Bool { self == .top || self == .bottom }
    /// Whether the overlay is the first part, from the top or the left.
    var isFirst: Bool { self == .top || self == .left }
    public var placement: CutawayPlacement { CutawayPlacement(rawValue: rawValue) }
    /// "Top half"; with another share "Top part".
    public func title(share: Double) -> String { rawValue.capitalized + (abs(share - 0.5) < 0.005 ? " half" : " part") }
}

public extension CutawayPlacement {
    /// Nil for the whole picture and for what is not drawn yet.
    var side: SplitSide? { SplitSide(rawValue: rawValue) }
    var isRendered: Bool { self == .full || side != nil }
}

public extension Cutaway {
    /// Shares the picture with the speaker, or (nil) covers it again. Half and half without a gap is not written down. An overlay that
    /// was small or moved fills its part: its old place was one on the whole picture.
    mutating func setSplit(_ side: SplitSide?, _ settings: SplitSettings = SplitSettings()) {
        if side != nil, placement.side == nil, let old = transform {
            let kept = OverlayTransform(opacity: old.opacity)
            transform = kept.isIdentity ? nil : kept
        }
        placement = side?.placement ?? .full
        split = side == nil || settings == SplitSettings() ? nil : settings
    }
}

/// The two parts of a split screen, in canvas fractions with a top-left origin.
public struct SplitLayout: Codable, Sendable, Equatable, Hashable {
    public let side: SplitSide
    public let overlay: NormalizedRect
    public let speaker: NormalizedRect

    /// Edges lie on every fourth pixel of the project's format (`CanvasShape.edgeStep`), so that the smaller preview has no seam
    /// between the parts.
    public init(side: SplitSide, _ settings: SplitSettings = SplitSettings(), format: Format) {
        let settings = settings.isValid ? settings : SplitSettings()
        let length = Double(max(1, side.isStacked ? format.height : format.width))
        let step = format.shape?.edgeStep ?? 4
        func snapped(_ pixels: Double) -> Double { (pixels / step).rounded() * step }
        let gap = snapped(settings.gap * length)
        let first = snapped((length - gap) * (side.isFirst ? settings.share : 1 - settings.share))
        func part(_ from: Double, _ to: Double) -> NormalizedRect {
            side.isStacked ? NormalizedRect(x: 0, y: from / length, width: 1, height: (to - from) / length)
                : NormalizedRect(x: from / length, y: 0, width: (to - from) / length, height: 1)
        }
        let parts = (part(0, first), part(first + gap, length))
        self.side = side
        (overlay, speaker) = side.isFirst ? parts : (parts.1, parts.0)
    }

    /// Nil for an overlay that does not share the picture. Settings from a newer version count as half and half.
    public init?(_ cutaway: Cutaway, format: Format) {
        guard let side = cutaway.placement.side else { return nil }
        self.init(side: side, cutaway.split ?? SplitSettings(), format: format)
    }

    /// The middle between a top and a bottom part; nil side by side.
    public var seam: Double? {
        guard side.isStacked else { return nil }
        return side.isFirst ? (overlay.maxY + speaker.y) / 2 : (speaker.maxY + overlay.y) / 2
    }

    /// The overlay's part in pixels of the project's format, even on both sides as video needs.
    public func overlaySize(_ format: Format) -> (Int, Int) {
        func even(_ part: Double, _ whole: Int) -> Int { part == 1 ? whole : max(2, Int((part * Double(whole) / 2).rounded()) * 2) }
        return (even(overlay.width, format.width), even(overlay.height, format.height))
    }

    /// Width by height of the speaker's part in a video of this shape.
    public func speakerAspect(width: Int, height: Int) -> Double {
        speaker.width * Double(width) / max(1, speaker.height * Double(height))
    }
}

public extension RenderTimeline {
    /// The split screen in force: that of the top overlay that has one.
    func split(at time: Double) -> SplitLayout? {
        cutaways.last { $0.split != nil && $0.outputStart <= time && time < $0.outputEnd }?.split
    }

    /// The layouts a stretch of the main track is shown in, besides the whole picture.
    func splits(from start: Double, to end: Double) -> [SplitLayout] {
        var found: [SplitLayout] = []
        for c in cutaways where c.outputStart < end && start < c.outputEnd {
            if let split = c.split, !found.contains(split) { found.append(split) }
        }
        return found
    }

    /// Where the middle of a caption goes when it sits on the seam of a split screen; nil = the style's place. Decided once per
    /// caption, by the split under at least half of it, so that no caption jumps.
    func seam(of caption: Caption) -> Double? {
        let length = caption.end - caption.start
        var best: (seam: Double, seconds: Double)?
        for c in cutaways {
            guard let seam = c.split?.seam else { continue }
            let seconds = min(caption.end, c.outputEnd) - max(caption.start, c.outputStart)
            if seconds > 0, seconds >= best?.seconds ?? 0 { best = (seam, seconds) }
        }
        return best.flatMap { $0.seconds >= length / 2 - 1e-6 ? $0.seam : nil }
    }
}

public extension NormalizedRect {
    /// The part of it inside `other`; no size when there is none.
    func clipped(to other: NormalizedRect) -> NormalizedRect {
        let left = max(x, other.x), top = max(y, other.y)
        return NormalizedRect(x: left, y: top, width: max(0, min(maxX, other.maxX) - left), height: max(0, min(maxY, other.maxY) - top))
    }

    /// Smaller by `margin` on every side.
    func inset(by margin: Double) -> NormalizedRect {
        NormalizedRect(x: x + margin, y: y + margin, width: max(0, width - 2 * margin), height: max(0, height - 2 * margin))
    }

    /// The same place in fractions of `part`.
    func within(_ part: NormalizedRect) -> NormalizedRect {
        guard part.width > 0, part.height > 0 else { return self }
        return NormalizedRect(x: (x - part.x) / part.width, y: (y - part.y) / part.height, width: width / part.width, height: height / part.height)
    }
}
