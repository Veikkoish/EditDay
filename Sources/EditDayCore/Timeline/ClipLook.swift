import Foundation

public extension Cut {
    /// How the picture is turned and mirrored.
    var orientation: ClipOrientation {
        get { ClipOrientation(rotation: rotation ?? 0, flipX: flipX ?? false, flipY: flipY ?? false) }
        set {
            rotation = newValue.rotation == 0 ? nil : newValue.rotation
            flipX = newValue.flipX ? true : nil
            flipY = newValue.flipY ? true : nil
        }
    }

    /// A part of this clip when it is divided. The transition and the fade in stay with its beginning, the fade out with its
    /// end, so a cut in the middle never fades.
    func piece(first: Bool = true, last: Bool = true) -> Cut {
        var piece = self
        if !first { (piece.transition, piece.fades) = (nil, piece.fades?.halves.right) }
        if !last { piece.fades = piece.fades?.halves.left }
        return piece
    }
}

extension Cut {
    /// The two can become one clip without a change to what is seen: same settings, and no fade where they meet.
    func continues(into next: Cut) -> Bool {
        hasSameSettings(as: next) && fades?.fadeOut ?? 0 == 0 && next.fades?.fadeIn ?? 0 == 0
    }

    /// Takes over the footage of `next`, which comes after it, and its fade out.
    mutating func append(_ next: Cut) {
        out = freeze == nil ? next.out : out + next.out - next.in
        guard let end = next.fades, end.fadeOut > 0 else { return fades = fades?.halves.left }
        var both = fades ?? ClipFades()
        both.fadeOut = end.fadeOut
        both.extras.merge(end.extras) { mine, _ in mine }
        fades = both
    }

    /// Framed, placed and turned like `other`, another clip of the same recording: for footage that comes back.
    mutating func takeLook(of other: Cut?) {
        guard let other else { return }
        (crop, videoGrade, transform, orientation, backdrop) = (other.crop, other.videoGrade, other.transform, other.orientation, other.backdrop)
    }
}

/// A change to how the pictures of V1 clips lie on the canvas; what is nil stays.
public struct ClipPictureChange: Sendable, Equatable {
    public var x: Double?
    public var y: Double?
    public var scale: Double?
    public var opacity: Double?
    public var fadeIn: Double?
    public var fadeOut: Double?
    /// Clockwise degrees as seen.
    public var rotation: Double?
    /// Mirror what is seen. A tilt leans the other way then, unless `rotation` is given too.
    public var flipX: Bool?
    public var flipY: Bool?
    /// Turned further by this many degrees, for clips that are not all turned alike.
    public var turn: Double?
    /// Leaning this much beside the quarter turn each clip has.
    public var tilt: Double?
    public var hidden: Bool?
    /// Show the whole picture, instead of filling the frame. It does not follow a face then.
    public var fits: Bool?
    /// The strength of the blurred copy around it; 0 = none.
    public var blur: Double?

    public init(x: Double? = nil, y: Double? = nil, scale: Double? = nil, opacity: Double? = nil, fadeIn: Double? = nil, fadeOut: Double? = nil,
                rotation: Double? = nil, flipX: Bool? = nil, flipY: Bool? = nil, turn: Double? = nil, tilt: Double? = nil, hidden: Bool? = nil,
                fits: Bool? = nil, blur: Double? = nil) {
        self.x = x; self.y = y; self.scale = scale; self.opacity = opacity
        self.fadeIn = fadeIn; self.fadeOut = fadeOut
        self.rotation = rotation; self.flipX = flipX; self.flipY = flipY; self.turn = turn; self.tilt = tilt; self.hidden = hidden
        self.fits = fits; self.blur = blur
    }

    /// In the middle at full size again, as recorded. Its fades, framing and backdrop stay.
    public static let reset = Self(x: 0, y: 0, scale: 1, opacity: 1, rotation: 0, flipX: false, flipY: false)

    public func applied(to cut: Cut) -> Cut {
        var out = cut
        if x != nil || y != nil || scale != nil || opacity != nil {
            var t = cut.transform ?? OverlayTransform()
            (t.x, t.y, t.scale, t.opacity) = (x ?? t.x, y ?? t.y, scale ?? t.scale, opacity ?? t.opacity)
            out.transform = t.isIdentity ? nil : t
        }
        if fadeIn != nil || fadeOut != nil {
            var f = cut.fades ?? ClipFades()
            (f.fadeIn, f.fadeOut) = (fadeIn ?? f.fadeIn, fadeOut ?? f.fadeOut)
            out.fades = f == ClipFades() ? nil : f
        }
        if rotation != nil || flipX != nil || flipY != nil || turn != nil || tilt != nil {
            var o = cut.orientation
            if let flipX, flipX != o.flipX { o = o.mirrored(horizontally: true) }
            if let flipY, flipY != o.flipY { o = o.mirrored(horizontally: false) }
            if let rotation { o = ClipOrientation(rotation: rotation, flipX: o.flipX, flipY: o.flipY) }
            if let tilt { o = o.turned(by: tilt - o.tilt) }
            out.orientation = turn.map(o.turned) ?? o
        }
        if let hidden { out.hidden = hidden ? true : nil }
        if let fits { out.crop = Crop.fitting(fits, cut.crop) }
        if let blur {
            var backdrop = cut.backdrop ?? ClipBackdrop()
            (backdrop.kind, backdrop.strength) = (.blur, blur)
            out.backdrop = blur == 0 ? nil : backdrop
        }
        return out
    }
}

public extension RenderTimeline {
    /// The ends of a V1 clip that have a fade which is not drawn, because the transition there is drawn instead.
    func fadesUnderTransitions(_ cutID: String) -> (in: Bool, out: Bool) {
        let all = joins
        guard let i = all.firstIndex(where: { $0.id == cutID }), let fades = segments[i].fades else { return (false, false) }
        return (fades.fadeIn > 0 && all[i].isDrawn, fades.fadeOut > 0 && i + 1 < all.count && all[i + 1].isDrawn)
    }
}

extension RenderTimeline.Segment {
    /// Nothing of the picture is ever on the canvas: switched off, see-through or moved out of it.
    public var isNeverSeen: Bool {
        guard hidden != true else { return true }
        guard backdrop == nil, let transform else { return false }
        let r = GraphicFootprint.rect(.full, transform), slack = 1e-6
        return transform.opacity <= 0 || r.x >= 1 - slack || r.y >= 1 - slack || r.maxX <= slack || r.maxY <= slack
    }
}
