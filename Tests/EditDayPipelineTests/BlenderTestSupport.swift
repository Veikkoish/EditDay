import CoreGraphics
import EditDayCore
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import EditDayGraphics
@testable import EditDayPipeline

/// Stands in for Blender: answers `inspect`, "saves" working copies and draws plain frames.
final class FakeBlender: BlenderRendering {
    struct Call: Sendable { var script: BlenderScript; var blend: String?; var job: [String: JSONValue] }

    let version: String? = "5.3.0"
    let scriptsDigest = "fake"
    private let state = Mutex<(calls: [Call], stopAfter: Int?, drawn: Int)>(([], nil, 0))
    /// Runs in the middle of a render, for edits that happen meanwhile.
    let during = Mutex<(@Sendable () async -> Void)?>(nil)
    let libraries = Mutex<[String]>([])
    /// Name and cameras of every scene; the first one is active.
    let scenes = Mutex<[(name: String, cameras: [String])]>([("Scene", [])])
    /// Seconds a frame is said to take, by samples.
    let speed = Mutex<@Sendable (Int) -> Double>({ _ in 0.01 })

    var calls: [Call] { state.withLock { $0.calls } }
    func calls(_ script: BlenderScript) -> [Call] { calls.filter { $0.script == script } }
    /// Frames drawn since the start, not counting ones that were already there.
    var drawn: Int { state.withLock { $0.drawn } }
    /// The next render is cancelled after this many frames.
    func stop(after frames: Int?) { state.withLock { $0.stopAfter = frames } }

    func run(_ script: BlenderScript, blend: URL?, job: [String: JSONValue], log: URL?,
             onFrame: (@Sendable (Int, Double) -> Void)?) async throws(BlenderError) -> JSONValue {
        state.withLock { $0.calls.append(Call(script: script, blend: blend?.path, job: job)) }
        do {
            switch script {
            case .inspect:
                let scenes = scenes.withLock { $0 }.enumerated().map { n, scene in JSONValue.object([
                    "name": .string(scene.name), "active": .bool(n == 0), "cameras": .array(scene.cameras.map { .string($0) }), "lights": .int(0), "fps": .number(24), "frameStart": .int(1),
                    "frameEnd": .int(24), "frameCurrent": .int(1), "engine": .string("CYCLES"), "animated": .array([]), "size": .array([.number(1)]),
                    "polygons": .int(12), "floors": .array([]), "parts": .array([]), "partCount": .int(1), "collections": .array([]), "materials": .array([]),
                ]) }
                return .object(["scenes": .array(scenes), "libraries": .array(libraries.withLock { $0 }.map { .string($0) }), "images": .array([]),
                                "notes": .array([]), "version": .string("5.3.0")])
            case .prepare, .build:
                let out = URL(fileURLWithPath: job["output"]?.stringValue ?? "")
                try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("copy \(state.withLock { $0.calls.count })".utf8).write(to: out)
                return .object(["notes": .array([])])
            case .shot:
                if let during = during.withLock({ $0 }) { await during() }
                return try draw(job, onFrame: onFrame)
            }
        } catch let error as BlenderError { throw error } catch { throw .script("\(error)") }
    }

    private func draw(_ job: [String: JSONValue], onFrame: (@Sendable (Int, Double) -> Void)?) throws -> JSONValue {
        let int = { (key: String) in Int(job[key]?.doubleValue ?? 0) }
        let folder = URL(fileURLWithPath: job["frames"]?.stringValue ?? "")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let views = job["views"]?.arrayValue
        let frames = views.map { Array(0..<$0.count) } ?? Array(stride(from: int("first"), to: int("last"), by: max(1, int("step"))))
        for frame in frames {
            let file = BlenderEncoder.file(frame, in: folder, offset: 0)
            guard !FileManager.default.fileExists(atPath: file.path) else { continue }
            let stopped = state.withLock { s -> Bool in
                if let left = s.stopAfter {
                    if left == 0 { s.stopAfter = nil; return true }
                    s.stopAfter = left - 1
                }
                s.drawn += 1
                return false
            }
            if stopped {
                try Data("cut off".utf8).write(to: file)
                throw BlenderError.cancelled
            }
            try Self.png(file, width: int("width"), height: int("height"), gray: CGFloat(frame % 50) / 50)
            onFrame?(frame, 0.01)
        }
        let seconds = speed.withLock { $0(int("samples")) }
        return .object(["times": .array(frames.map { _ in .number(seconds) }), "offset": .int(0), "notes": .array([]), "names": .array((views ?? []).map { $0["name"] ?? .string("") })])
    }

    static func png(_ url: URL, width: Int, height: Int, gray: CGFloat) throws {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw BlenderError.frames("no context") }
        ctx.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage(), let out = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw BlenderError.frames("no image")
        }
        CGImageDestinationAddImage(out, image, nil)
        CGImageDestinationFinalize(out)
    }
}

/// A session fixture (6 s, 7 words, small frames) with a model on a fake Desktop.
struct BlenderFixture {
    let f: SessionFixture
    let blender = FakeBlender()
    let model: URL
    let shots: BlenderShots

    init() throws {
        f = try SessionFixture()
        try f.store.mutate(command: "test-format") { p in
            p.format = EditDayCore.Format(width: 320, height: 568, fps: 30)
            return "small"
        }
        let desk = f.sb.root.appendingPathComponent("Desktop/Lamp", isDirectory: true)
        try FileManager.default.createDirectory(at: desk, withIntermediateDirectories: true)
        model = desk.appendingPathComponent("lamp.blend")
        try Data("model v1".utf8).write(to: model)
        shots = BlenderShots(projectDir: f.dir, paths: f.sb.paths, renderer: blender, finder: BlendFinder(paths: f.sb.paths),
                              freeSpace: { .max })
    }

    func request(_ placement: BlenderPlacement, _ change: (inout BlenderShots.AddRequest) -> Void = { _ in }) -> BlenderShots.AddRequest {
        var r = BlenderShots.AddRequest(file: model.path, placement: placement)
        change(&r)
        return r
    }

    func project() throws -> Project { try f.store.load() }
}
