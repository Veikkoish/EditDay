import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Turns rendered PNG frames into the clip the timeline plays: HEVC, with premultiplied alpha when transparent.
public enum BlenderEncoder {
    public struct Job: Sendable {
        /// Folder of `f_0000.png`…
        public var frames: URL
        /// Number in the name of shot frame 0.
        public var offset: Int
        public var range: Range<Int>
        /// Every n-th frame exists and is held for n.
        public var step: Int
        public var width: Int
        public var height: Int
        public var fps: Double
        public var transparent: Bool

        public init(frames: URL, offset: Int, range: Range<Int>, step: Int, width: Int, height: Int, fps: Double, transparent: Bool) {
            self.frames = frames; self.offset = offset; self.range = range; self.step = step
            self.width = width; self.height = height; self.fps = fps; self.transparent = transparent
        }
    }

    /// The frames to render for `range`: every `step`-th from its start.
    public static func rendered(_ range: Range<Int>, step: Int) -> [Int] { Array(stride(from: range.lowerBound, to: range.upperBound, by: max(1, step))) }

    public static func file(_ frame: Int, in folder: URL, offset: Int) -> URL {
        folder.appendingPathComponent(String(format: "f_%04d.png", frame + offset))
    }

    /// Whether a frame was written to its end. Blender skips files that exist, so a cut-off one must go first.
    public static func isComplete(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 20, (try? handle.seek(toOffset: size - 8)) != nil,
              let tail = try? handle.read(upToCount: 4) else { return false }
        return tail == Data("IEND".utf8)
    }

    /// Writes `job` to `url`. Nothing is left there after a failure.
    @MainActor
    public static func encode(_ job: Job, to url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws(BlenderError) {
        let writer: AlphaVideoWriter
        do { writer = try AlphaVideoWriter(url: url, width: job.width, height: job.height, fps: job.fps, transparent: job.transparent) } catch {
            throw .encode(error.description)
        }
        do {
            let frames = rendered(job.range, step: job.step)
            for (n, frame) in frames.enumerated() {
                let source = file(frame, in: job.frames, offset: job.offset)
                let image = try await load(source, width: job.width, height: job.height)
                let buffer = try writer.makeBuffer()
                try PixelFrames.draw(image, into: buffer)
                for held in frame..<min(frame + max(1, job.step), job.range.upperBound) {
                    try await writer.append(buffer, frame: held - job.range.lowerBound)
                }
                progress?(Double(n + 1) / Double(frames.count))
            }
            try await writer.finish()
        } catch {
            writer.cancel()
            if let error = error as? BlenderError { throw error }
            if let error = error as? MotionError { throw error == .cancelled ? .cancelled : .encode(error.description) }
            throw .encode(error.localizedDescription)
        }
    }

    /// Decodes off the main actor. Blender's values are display-ready sRGB, so they are taken as they are.
    @concurrent
    static func load(_ url: URL, width: Int, height: Int) async throws(BlenderError) -> CGImage {
        if Task.isCancelled { throw .cancelled }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { throw .frames("\(url.lastPathComponent) is missing or damaged") }
        guard image.width == width, image.height == height else {
            throw .frames("\(url.lastPathComponent) is \(image.width)×\(image.height), not \(width)×\(height)")
        }
        return image.copy(colorSpace: PixelFrames.sRGB) ?? image
    }
}
