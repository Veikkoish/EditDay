import Foundation

/// What a virtual camera sees of a picture: the picture point at the middle of the frame, how close, and how turned.
/// `x`/`y` are fractions of the upright, cropped picture (top-left origin). Zoom 1 is the usual cover fit.
public struct CameraView: Codable, Sendable, Equatable {
    public static let zoomRange = 0.2...20.0

    public var x: Double
    public var y: Double
    public var zoom: Double
    /// Clockwise turn of the picture in degrees, like nudging a sheet of paper on a table.
    public var rotation: Double
    /// The picture is mirrored about `x`/`y` before it is turned. Only a V1 clip does that (`ClipOrientation`), so it is never saved.
    public var flipX = false
    public var flipY = false

    public init(x: Double = 0.5, y: Double = 0.5, zoom: Double = 1, rotation: Double = 0) {
        self.x = x; self.y = y; self.zoom = zoom; self.rotation = rotation
    }

    enum CodingKeys: String, CodingKey { case x, y, zoom, rotation }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
        zoom = try c.decodeIfPresent(Double.self, forKey: .zoom) ?? 1
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
    }

    public var isValid: Bool {
        [x, y, zoom, rotation].allSatisfy(\.isFinite) && (0...1).contains(x) && (0...1).contains(y)
            && Self.zoomRange.contains(zoom) && (-180...180).contains(rotation)
    }

    /// Fraction of the picture's width and height the frame covers (above 1 when the picture is smaller than it).
    public func visible(pictureAspect: Double, frameAspect: Double) -> (width: Double, height: Double) {
        guard pictureAspect > 0, frameAspect > 0, zoom > 0 else { return (1, 1) }
        return (min(1, frameAspect / pictureAspect) / zoom, min(1, pictureAspect / frameAspect) / zoom)
    }

    /// The nearest view that does not look past the picture's edges. An axis the picture cannot fill is centered.
    public func clamped(pictureAspect: Double, frameAspect: Double) -> Self {
        let size = visible(pictureAspect: pictureAspect, frameAspect: frameAspect)
        func clamp(_ v: Double, _ part: Double) -> Double { part >= 1 ? 0.5 : min(max(v, part / 2), 1 - part / 2) }
        var view = self
        view.x = clamp(x, size.width)
        view.y = clamp(y, size.height)
        return view
    }

    /// Zoom is mixed geometrically, so a move looks equally fast from far away and close up.
    public static func mix(_ a: Self, _ b: Self, _ t: Double) -> Self {
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        return Self(x: mix(a.x, b.x), y: mix(a.y, b.y), zoom: a.zoom * pow(b.zoom / a.zoom, t),
                    rotation: mix(a.rotation, b.rotation))
    }
}

/// A camera view at a time in the original overlay's local seconds (the time base of `OverlayKeyframe`).
/// The camera moves over the picture inside its frame; `OverlayTransform` moves the whole frame on the canvas.
public struct CameraKeyframe: Codable, Sendable, Equatable, TimedKeyframe {
    public var time: Double
    public var view: CameraView
    public var interpolation: KeyframeInterpolation

    public init(time: Double, view: CameraView, interpolation: KeyframeInterpolation = .smooth) {
        self.time = time; self.view = view; self.interpolation = interpolation
    }

    enum CodingKeys: String, CodingKey { case time, view, interpolation }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Double.self, forKey: .time)
        view = try c.decode(CameraView.self, forKey: .view)
        interpolation = try c.decodeIfPresent(KeyframeInterpolation.self, forKey: .interpolation) ?? .smooth
    }

    public var keyTime: Double { time }
    public var isValid: Bool { time.isFinite && time >= 0 && view.isValid }

    /// Nil without keys: the picture is then drawn exactly as before cameras existed.
    public static func value(at time: Double, keys: [Self]) -> CameraView? {
        KeyframeCurve.sample(at: time, keys: keys, value: { $0.view }, blend: CameraView.mix)
    }
}
