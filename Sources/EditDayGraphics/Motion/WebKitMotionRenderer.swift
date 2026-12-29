import CoreVideo
import Foundation

/// `MotionRendering` on WebKit (ADR 0017): page → virtual-clock frames → premultiplied BGRA → HEVC with alpha.
///
/// The page is the template `<template>.html` from the built-in templates folder, or `spec.htmlPath`. All WebKit
/// work runs on the main actor; nothing blocks the cooperative pool. Output goes to a hidden temporary file next to
/// `url` and is moved into place only after the writer finishes, so a failure, timeout or cancellation leaves no
/// partial file (and an existing file at `url` untouched).
public struct WebKitMotionRenderer: MotionRendering {
    public let backend = "webkit-1"
    /// Per frame (script + render promise + snapshot) and page load (navigation + fonts) deadlines.
    public var frameTimeout: Duration
    public var loadTimeout: Duration
    /// Loop guard: a piece longer than `maxFrames` is refused up front, and a render that has run longer than
    /// `maxWall` in total (a page that never settles into a steady frame time) is aborted with `MotionError.limit`.
    public var maxFrames: Int
    public var maxWall: Duration
    var templatesDirectory: URL?

    public static let defaultMaxFrames = 18_000
    public static let defaultMaxWall: Duration = .seconds(900)

    public init(frameTimeout: Duration = .seconds(10), loadTimeout: Duration = .seconds(20),
                maxFrames: Int = WebKitMotionRenderer.defaultMaxFrames,
                maxWall: Duration = WebKitMotionRenderer.defaultMaxWall) {
        self.frameTimeout = frameTimeout
        self.loadTimeout = loadTimeout
        self.maxFrames = maxFrames
        self.maxWall = maxWall
        self.templatesDirectory = MotionRenderers.templatesDirectory
    }

    public func render(_ spec: MotionSpec, to url: URL, progress: (@Sendable (Double) -> Void)?)
        async throws(MotionError) -> MotionRenderReport
    {
        let page = try pageURL(spec)
        return try await Self.renderOnMain(spec, page: page, to: url, frameTimeout: frameTimeout,
                                           loadTimeout: loadTimeout, maxFrames: maxFrames, maxWall: maxWall,
                                           progress: progress)
    }

    func pageURL(_ spec: MotionSpec) throws(MotionError) -> URL {
        let url: URL
        switch (spec.template, spec.htmlPath) {
        case (let template?, nil):
            let name = spec.page ?? template
            guard !name.isEmpty, !name.contains("/"), !name.contains(".."), let dir = templatesDirectory else {
                throw .page("unknown template \(name)")
            }
            url = dir.appendingPathComponent("\(name).html")
        case (nil, let path?):
            guard path.hasPrefix("/") else { throw .page("htmlPath must be absolute at render time: \(path)") }
            url = URL(fileURLWithPath: path)
        default:
            throw .page("give exactly one of template or htmlPath")
        }
        guard FileManager.default.fileExists(atPath: url.path) else { throw .page("no page at \(url.path)") }
        return url
    }

    @MainActor
    static func renderOnMain(_ spec: MotionSpec, page: URL, to url: URL, frameTimeout: Duration,
                             loadTimeout: Duration, maxFrames: Int = defaultMaxFrames,
                             maxWall: Duration = defaultMaxWall, progress: (@Sendable (Double) -> Void)?)
        async throws(MotionError) -> MotionRenderReport
    {
        guard (1...4).contains(spec.scale ?? 1), spec.width > 0, spec.height > 0, spec.width % 2 == 0, spec.height % 2 == 0, spec.fps > 0,
              spec.duration > 0, spec.duration <= 600
        else { throw .page("bad size, fps or duration: \(spec.width)x\(spec.height) @ \(spec.fps) for \(spec.duration) s") }
        guard spec.frameCount <= maxFrames else {
            throw .limit("\(spec.frameCount) frames exceed the cap of \(maxFrames)")
        }
        let start = Date()
        let wallLimit = Double(maxWall.components.seconds) + Double(maxWall.components.attoseconds) / 1e18
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw .writer("cannot create \(dir.path): \(error.localizedDescription)")
        }
        let temp = dir.appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).partial-\(UUID().uuidString).mov")
        let capture = try WebFrameCapture(host: try PageHost(spec), method: .kvc, density: spec.scale ?? 1, frameTimeout: frameTimeout,
                                          loadTimeout: loadTimeout)
        defer { capture.close() }
        var writer: AlphaVideoWriter?
        do throws(MotionError) {
            try await capture.load(page)
            let w = try AlphaVideoWriter(url: temp, width: spec.pixelWidth, height: spec.pixelHeight, fps: spec.fps)
            writer = w
            let frames = spec.frameCount
            for n in 0..<frames {
                if Task.isCancelled { throw MotionError.cancelled }
                if Date().timeIntervalSince(start) > wallLimit {
                    throw MotionError.limit("still rendering after \(Int(wallLimit)) s at frame \(n) of \(frames)")
                }
                let images = try await capture.frame(n, at: Double(n) / spec.fps + (spec.skipStart ?? 0))
                guard images.primary.width == spec.pixelWidth, images.primary.height == spec.pixelHeight else {
                    throw MotionError.page("snapshot is \(images.primary.width)x\(images.primary.height), "
                        + "expected \(spec.pixelWidth)x\(spec.pixelHeight)")
                }
                let buffer = try w.makeBuffer()
                try PixelFrames.draw(images.primary, into: buffer)
                try await w.append(buffer, frame: n)
                progress?(Double(n + 1) / Double(frames))
            }
            if Task.isCancelled { throw MotionError.cancelled }
            try await w.finish()
            try replace(url, with: temp)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            return MotionRenderReport(frames: frames, wallSeconds: (Date().timeIntervalSince(start) * 1000).rounded() / 1000,
                                      bytes: bytes, alphaMode: AlphaVideoWriter.alphaMode, backend: "webkit-1")
        } catch {
            writer?.cancel()
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    @MainActor
    private static func replace(_ url: URL, with temp: URL) throws(MotionError) {
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: url)
            }
        } catch {
            throw .writer("cannot move the render into place: \(error.localizedDescription)")
        }
    }
}
