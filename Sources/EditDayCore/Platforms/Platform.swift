import Foundation

/// A rect in normalized (0–1) coordinates, origin top-left, y down. Which box it is normalized to is
/// documented at each use: either the phone SCREEN or the 9:16 video CANVAS.
public struct NormalizedRect: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public static let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    /// True when `other` lies entirely inside this rect (same coordinate space).
    public func contains(_ other: NormalizedRect, tolerance: Double = 1e-9) -> Bool {
        other.x >= x - tolerance && other.y >= y - tolerance
            && other.maxX <= maxX + tolerance && other.maxY <= maxY + tolerance
    }

    /// True when the two rects share a positive area (touching edges do not count).
    public func intersects(_ other: NormalizedRect) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }
}

/// How one social app shows a 9:16 video, and where its UI covers it.
/// Loaded from `Resources/platforms/<id>.json`; see docs/research/platform-safe-zones.md for sources.
///
/// Two coordinate spaces, both normalized 0–1 with a top-left origin:
/// - SCREEN: the whole phone display (`screen` aspect). `video.rect` and every `overlays[].rect` use it.
/// - CANVAS: the exported 9:16 video frame. `safeZone` uses it (same space as caption frames / render pixels).
/// Convert with `screenRect(fromCanvas:)` and `canvasRect(fromScreen:)`.
public struct Platform: Codable, Sendable, Equatable, Identifiable {
    public enum ID: String, Codable, Sendable, CaseIterable, Hashable {
        case tiktok, instagram, shorts
    }

    /// Phone display aspect as width:height units (e.g. 9 × 19.5).
    public struct Screen: Codable, Sendable, Equatable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) { self.width = width; self.height = height }
        /// width / height
        public var aspect: Double { width / height }
    }

    public enum FillMode: String, Codable, Sendable {
        /// Scale to cover `rect`, centered; the overflow is cropped.
        case aspectFill
        /// Scale to fit inside `rect`, centered; the rest is letterboxed.
        case aspectFit
    }

    public struct Video: Codable, Sendable, Equatable {
        /// SCREEN space: the box the app shows the video in (clip to it).
        public var rect: NormalizedRect
        public var fill: FillMode
        public init(rect: NormalizedRect, fill: FillMode) { self.rect = rect; self.fill = fill }
    }

    public struct Overlay: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        /// Open set. Currently: statusBar, tabs, topButton, rightColumn, bottomText, nav.
        public var kind: String
        /// SCREEN space.
        public var rect: NormalizedRect
        public init(id: String, kind: String, rect: NormalizedRect) { self.id = id; self.kind = kind; self.rect = rect }
    }

    public struct Source: Codable, Sendable, Equatable {
        public var urls: [String]
        /// Date the values were checked, `YYYY-MM-DD`.
        public var date: String
        public var note: String
        public init(urls: [String], date: String, note: String) { self.urls = urls; self.date = date; self.note = note }
    }

    public var id: ID
    public var name: String
    public var screen: Screen
    public var video: Video
    public var overlays: [Overlay]
    /// CANVAS space: captions and graphics must stay inside this rect.
    public var safeZone: NormalizedRect
    public var source: Source

    public init(id: ID, name: String, screen: Screen, video: Video, overlays: [Overlay],
                safeZone: NormalizedRect, source: Source) {
        self.id = id; self.name = name; self.screen = screen; self.video = video
        self.overlays = overlays; self.safeZone = safeZone; self.source = source
    }

    /// Of the videos these apps show full screen; other shapes have no platform zones (`SafeZones`).
    public static let canvasAspect = 9.0 / 16

    /// SCREEN-space rect of the whole (uncropped) `canvasAspect` video frame. With `aspectFill` it extends
    /// past `video.rect` on one axis.
    public func videoFrame(canvasAspect: Double = Platform.canvasAspect) -> NormalizedRect {
        let box = video.rect
        let boxAspect = box.width * screen.width / (box.height * screen.height)
        let wider = canvasAspect > boxAspect
        let fitHeight = (video.fill == .aspectFill) == wider
        var w = box.width, h = box.height
        if fitHeight {
            w = box.height * screen.height * canvasAspect / screen.width
        } else {
            h = box.width * screen.width / canvasAspect / screen.height
        }
        return NormalizedRect(x: box.x + (box.width - w) / 2, y: box.y + (box.height - h) / 2, width: w, height: h)
    }

    /// CANVAS → SCREEN. The result is not clipped to `video.rect`.
    public func screenRect(fromCanvas r: NormalizedRect, canvasAspect: Double = Platform.canvasAspect) -> NormalizedRect {
        let f = videoFrame(canvasAspect: canvasAspect)
        return NormalizedRect(x: f.x + r.x * f.width, y: f.y + r.y * f.height, width: r.width * f.width, height: r.height * f.height)
    }

    /// SCREEN → CANVAS. Screen areas outside the video frame map outside 0–1.
    public func canvasRect(fromScreen r: NormalizedRect, canvasAspect: Double = Platform.canvasAspect) -> NormalizedRect {
        let f = videoFrame(canvasAspect: canvasAspect)
        return NormalizedRect(x: (r.x - f.x) / f.width, y: (r.y - f.y) / f.height, width: r.width / f.width, height: r.height / f.height)
    }
}

/// How one caption frame sits against a platform's safe zone and right action column. Shared by `eday eval` and the app.
public struct SafeZoneFinding: Sendable, Equatable {
    /// How far the frame sticks out past each safe-zone edge (fraction of canvas width or height; <= 0 = inside).
    public var top, bottom, left, right: Double
    /// Deepest intersection with a `rightColumn` overlay (the shorter side of the shared area; 0 = none).
    public var actionColumn: Double
    public var tolerance: Double

    public var worst: Double { max(top, bottom, left, right, actionColumn) }
    public var isViolation: Bool { worst > tolerance }
}

extension Platform {
    /// Checks a CANVAS-space caption frame.
    public func safeZoneFinding(for r: NormalizedRect, tolerance: Double = 0.0005) -> SafeZoneFinding {
        let column = overlays.filter { $0.kind == "rightColumn" }.map { overlay -> Double in
            let o = canvasRect(fromScreen: overlay.rect)
            return max(0, min(min(r.maxX, o.maxX) - max(r.x, o.x), min(r.maxY, o.maxY) - max(r.y, o.y)))
        }.max() ?? 0
        let z = safeZone
        return SafeZoneFinding(top: z.y - r.y, bottom: r.maxY - z.maxY, left: z.x - r.x, right: r.maxX - z.maxX,
                               actionColumn: column, tolerance: tolerance)
    }
}
