import Foundation

/// How a V1 clip's upright picture is turned and mirrored inside the frame. It is mirrored first and then turned, so `rotation`
/// is what is seen: clockwise, whatever is mirrored. A turned picture is enlarged just enough to fill the frame.
public struct ClipOrientation: Codable, Sendable, Equatable {
    /// Clockwise degrees, above -180 up to 180.
    public private(set) var rotation: Double
    public var flipX: Bool
    public var flipY: Bool

    public init(rotation: Double = 0, flipX: Bool = false, flipY: Bool = false) {
        self.rotation = Self.normalized(rotation); self.flipX = flipX; self.flipY = flipY
    }

    public var isRest: Bool { rotation == 0 && !flipX && !flipY }

    /// The same angle above -180 up to 180; 0 for what is no angle.
    public static func normalized(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let rest = degrees.truncatingRemainder(dividingBy: 360)
        return rest > 180 ? rest - 360 : rest <= -180 ? rest + 360 : rest == 0 ? 0 : rest
    }

    /// Turned further by `degrees`, as seen.
    public func turned(by degrees: Double) -> Self { Self(rotation: rotation + degrees, flipX: flipX, flipY: flipY) }

    /// What is seen, mirrored left to right or top to bottom. A turned picture leans the other way then, so a level horizon
    /// stays level.
    public func mirrored(horizontally: Bool) -> Self {
        Self(rotation: -rotation, flipX: flipX != horizontally, flipY: flipY == horizontally)
    }

    /// The nearest quarter turn, and what is left of the angle beside it (at most 45 either way).
    public var quarter: Double { Self.normalized((rotation / 90).rounded() * 90) }
    public var tilt: Double { Self.normalized(rotation - quarter) }

    // MARK: - Geometry

    /// Exact at quarter turns.
    private var axes: (cos: Double, sin: Double) {
        switch rotation {
        case 0: (1, 0)
        case 90: (0, 1)
        case -90: (0, -1)
        case 180: (-1, 0)
        default: (cos(rotation * .pi / 180), sin(rotation * .pi / 180))
        }
    }

    /// How a picture fills a frame: frame units per picture unit, and the parts of the picture's width and height that the turned
    /// frame reaches over. 1 = the whole of it, so there is nothing to choose along that side.
    public func cover(picture: (width: Double, height: Double), frame: (width: Double, height: Double)) -> (scale: Double, width: Double, height: Double) {
        guard picture.width > 0, picture.height > 0, frame.width > 0, frame.height > 0 else { return (1, 1, 1) }
        let c = abs(axes.cos), s = abs(axes.sin)
        let width = frame.width * c + frame.height * s, height = frame.width * s + frame.height * c
        let scale = max(width / picture.width, height / picture.height)
        return (scale, min(1, width / (scale * picture.width)), min(1, height / (scale * picture.height)))
    }

    /// How the whole of a picture lies inside a frame: as `cover`, with parts above 1 along a side it does not fill.
    public func contain(picture: (width: Double, height: Double), frame: (width: Double, height: Double)) -> (scale: Double, width: Double, height: Double) {
        guard picture.width > 0, picture.height > 0, frame.width > 0, frame.height > 0 else { return (1, 1, 1) }
        let c = abs(axes.cos), s = abs(axes.sin)
        let scale = min(frame.width / (picture.width * c + picture.height * s), frame.height / (picture.width * s + picture.height * c))
        return (scale, (frame.width * c + frame.height * s) / (scale * picture.width), (frame.width * s + frame.height * c) / (scale * picture.height))
    }

    /// The way down in the frame, as a direction in the recording.
    var down: (x: Double, y: Double) { (flipX ? -axes.sin : axes.sin, flipY ? -axes.cos : axes.cos) }
}
