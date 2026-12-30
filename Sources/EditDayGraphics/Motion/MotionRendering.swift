import EditDayCore
import Foundation

/// The background a motion piece draws behind its content (the page draws it, from `edHost.backdrop`).
public enum Backdrop: String, Codable, Sendable, Hashable, CaseIterable {
    /// Black 65 %, 300 ms fade in and out (DEFAULT).
    case scrim
    /// Dark and opaque: a full cutaway.
    case solid
    /// Nothing: small overlays only.
    case none
}

/// Everything a renderer needs for one piece. Pipeline (B) builds it from project.json (`MotionPieces.spec`).
public struct MotionSpec: Codable, Sendable, Hashable {
    /// Template name (`Resources/motion/templates/<name>.html`), or nil when `htmlPath` is given.
    public var template: String?
    /// Another built-in page that draws this template (`text-box` for a `text-card` with a box of its own). Nil = the template's; part of
    /// the cache hash only when set.
    public var page: String?
    /// Bespoke page; absolute at render time (project-relative in project.json).
    public var htmlPath: String?
    /// Template params (validated against `<template>.params.schema.json` by B).
    public var values: JSONValue
    /// Seconds from the piece start (resolved from word anchors by Pipeline).
    public var cues: [String: Double]
    /// CANVAS space; content must stay inside (`SafeArea.motionBox`).
    public var safeBox: NormalizedRect
    public var backdrop: Backdrop
    public var width: Int
    public var height: Int
    public var fps: Double
    public var duration: Double
    /// Seconds at the page's own start and end that are left out, because the overlay comes in or goes out some other way
    /// than with the page's fade. The page is told a duration that much longer. Nil = none; part of the cache hash only when set.
    public var skipStart: Double?
    public var skipEnd: Double?
    /// File pixels per page pixel, for exports larger than the project: the page is laid out as ever and drawn sharper. Nil = 1; part of
    /// the cache hash only when set.
    public var scale: Int?
    /// Values the host adds for a text card that is typed: when its first letter is there, and how long after it the last one is.
    public static let typeStart = "typeStart", typeSeconds = "typeSeconds"
    var pixelWidth: Int { width * (scale ?? 1) }
    var pixelHeight: Int { height * (scale ?? 1) }

    public init(template: String? = nil, htmlPath: String? = nil, values: JSONValue = .object([:]),
                cues: [String: Double] = [:], safeBox: NormalizedRect, backdrop: Backdrop = .scrim,
                width: Int, height: Int, fps: Double, duration: Double) {
        self.template = template; self.htmlPath = htmlPath; self.values = values; self.cues = cues
        self.safeBox = safeBox; self.backdrop = backdrop
        self.width = width; self.height = height; self.fps = fps; self.duration = duration
    }

    /// Frames rendered: `round(duration × fps)`, at least 1.
    public var frameCount: Int { max(1, Int((duration * fps).rounded())) }
}

/// Result of one render.
public struct MotionRenderReport: Codable, Sendable, Equatable {
    public var frames: Int
    public var wallSeconds: Double
    public var bytes: Int
    public var alphaMode: String
    public var backend: String
}

/// Renders a `MotionSpec` to an HEVC-with-alpha `.mov` (premultiplied, Rec.709 tags, no audio).
///
/// Implementations must not block the cooperative pool. On any failure or cancellation nothing is left at `url`
/// (an existing file there is replaced only on success).
public protocol MotionRendering: Sendable {
    /// "webkit-1" | "coreanimation-1"; part of the cache hash.
    var backend: String { get }
    func render(_ spec: MotionSpec, to url: URL, progress: (@Sendable (Double) -> Void)?)
        async throws(MotionError) -> MotionRenderReport
}

public enum MotionRenderers {
    /// Backend id of `default()` (part of the cache hash), without instantiating a renderer.
    public static let defaultBackend = "webkit-1"

    /// The spike's winner (ADR 0017): WebKit.
    public static func `default`() -> any MotionRendering { WebKitMotionRenderer() }

    /// Folder of the built-in templates (`<name>.html` + `<name>.params.schema.json`), nil if missing.
    public static var templatesDirectory: URL? {
        Bundle.module.url(forResource: "templates", withExtension: nil, subdirectory: "motion")
    }
}
