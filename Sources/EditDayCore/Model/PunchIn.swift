import Foundation

/// A clip shown a little closer, so that a jump cut to it looks meant. Stands still: there is no zoom to watch.
/// Unknown JSON fields are kept in `extras`.
public struct PunchIn: Codable, Sendable, Equatable {
    /// 1.12 = 12 % closer.
    public var scale: Double
    /// The point that keeps its place in the frame, in fractions of the upright picture from its top left: the face when it was
    /// set. Nil = the middle. Stored, so that splitting or trimming the clip never moves the picture.
    public var x: Double?
    public var y: Double?
    public var extras: [String: JSONValue]

    public static let defaultScale = 1.12
    /// Less does not look meant, more is not gentle.
    public static let range = 1.05...1.5

    public init(scale: Double = defaultScale, x: Double? = nil, y: Double? = nil, extras: [String: JSONValue] = [:]) {
        self.scale = scale; self.x = x; self.y = y; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys { case scale, x, y }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? Self.defaultScale
        x = try c.decodeIfPresent(Double.self, forKey: .x)
        y = try c.decodeIfPresent(Double.self, forKey: .y)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(scale, forKey: .scale)
        try c.encodeIfPresent(x, forKey: .x)
        try c.encodeIfPresent(y, forKey: .y)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    public var isValid: Bool { scale.isFinite && (1...4).contains(scale) && [x, y].allSatisfy { $0.map { (0...1).contains($0) } ?? true } }

    // MARK: - Sharpness

    /// The most a recording is enlarged in all. A horizontal 1080p recording in a 1080×1920 video is at 1.78 already.
    public static let mostEnlarged = 2.0

    /// The closest a picture may be shown without going past `mostEnlarged`; below `range` there are too few pixels for a punch-in.
    /// `steadied` is what stabilization enlarges it by; a turned picture is enlarged to fill the frame too.
    public static func closest(picture: (width: Double, height: Double), video: (width: Double, height: Double), steadied: Double = 1,
                               orientation: ClipOrientation = .init(), fits: Bool = false) -> Double {
        guard picture.width > 0, picture.height > 0, steadied > 0 else { return 1 }
        let fill = fits ? orientation.contain(picture: picture, frame: video).scale : orientation.cover(picture: picture, frame: video).scale
        return min(range.upperBound, mostEnlarged / (fill * steadied))
    }
}

/// Which part of its upright picture a V1 clip shows.
public enum ClipFraming {
    /// Nil = the middle, as every clip without these settings has always been drawn. `face`: the middle of the frame when it goes
    /// with the speaker. A turned picture always fills the frame: a punch-in comes on top of the enlargement that takes. `fits`: the
    /// whole picture lies in the frame instead. It has no `face` then, and stays in the middle along a side it does not fill.
    public static func view(face: PicturePoint?, punch: PunchIn?, orientation: ClipOrientation = .init(), fits: Bool = false,
                            pictureAspect: Double, frameAspect: Double) -> CameraView? {
        guard face != nil || punch != nil || !orientation.isRest || fits,
              pictureAspect > 0, pictureAspect.isFinite, frameAspect > 0, frameAspect.isFinite else { return nil }
        let picture = (width: pictureAspect, height: 1.0), frame = (width: frameAspect, height: 1.0)
        let seen = fits ? orientation.contain(picture: picture, frame: frame) : orientation.cover(picture: picture, frame: frame), face = fits ? nil : face
        func inside(_ v: Double, _ part: Double) -> Double { part >= 1 ? 0.5 : min(max(v, part / 2), 1 - part / 2) }
        var view = CameraView(x: inside(face?.x ?? 0.5, seen.width), y: inside(face?.y ?? 0.5, seen.height),
                              zoom: seen.scale / ClipOrientation().cover(picture: picture, frame: frame).scale, rotation: orientation.rotation)
        (view.flipX, view.flipY) = (orientation.flipX, orientation.flipY)
        guard let punch else { return view }
        func near(_ v: Double, _ middle: Double, _ part: Double) -> Double {
            // The fixed point lies in the frame, so the closer picture always fills it.
            let fixed = min(max(v, middle - part / 2), middle + part / 2)
            return fixed + (middle - fixed) / punch.scale
        }
        // A frame that goes with the face has it in its middle already, wherever it walks.
        if face == nil { view.x = near(punch.x ?? 0.5, view.x, seen.width) }
        view.y = near(punch.y ?? view.y, view.y, seen.height)
        view.zoom *= punch.scale
        if fits { (view.x, view.y) = (inside(view.x, seen.width / punch.scale), inside(view.y, seen.height / punch.scale)) }
        return view
    }
}
