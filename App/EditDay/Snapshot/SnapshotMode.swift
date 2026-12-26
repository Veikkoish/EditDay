import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

/// Headless snapshot: `EditDay --snapshot <view> <out.png> [--project <path>] [--time <s>] [--preset <id>]` renders a view to PNG and exits.
/// `--time` is the output time of the phone still or the timeline playhead (default: the middle of the first caption).
/// `timeline` also takes `--select <cutaway-id|card:N>` (N = grouped-card index) for the inspector.
/// `--preset <id>` restyles the captions first, on a scratch copy of the project (the real one is never written).
/// `--light` draws in light mode (default: dark).
/// `--native` draws through a window that is never shown, so sliders, switches, buttons and scroll views appear as in the app.
/// The project is opened without watching and is never marked active or modified.
enum SnapshotMode {
    static var isRequested: Bool { CommandLine.arguments.contains("--snapshot") }

    @MainActor
    static func run() -> Never {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), args.count > i + 2 else {
            fail("usage: --snapshot <view> <out.png> [--project <path>] [--time <s>]", code: 2)
        }
        let name = args[i + 1], out = args[i + 2]
        guard let kind = SnapshotKind(rawValue: name) else {
            fail("unknown snapshot view '\(name)' (supported: \(SnapshotKind.allCases.map(\.rawValue).joined(separator: ", ")))", code: 2)
        }
        var project: String?
        if let p = args.firstIndex(of: "--project") {
            guard args.count > p + 1 else { fail("--project needs a path", code: 2) }
            project = args[p + 1]
        }
        var time: Double?
        if let t = args.firstIndex(of: "--time") {
            guard args.count > t + 1, let value = Double(args[t + 1]), value.isFinite, value >= 0 else {
                fail("--time needs seconds >= 0", code: 2)
            }
            time = value
        }
        let timeArg = time
        var select: String?
        if let s = args.firstIndex(of: "--select") {
            guard args.count > s + 1 else { fail("--select needs a cutaway id or card:N", code: 2) }
            select = args[s + 1]
        }
        let selectArg = select
        var preset: String?
        if let r = args.firstIndex(of: "--preset") {
            guard args.count > r + 1 else { fail("--preset needs a style id", code: 2) }
            preset = args[r + 1]
        }
        let presetArg = preset
        _ = NSApplication.shared
        let light = args.contains("--light"), native = args.contains("--native")
        NSApp.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { @Sendable in fail("snapshot timed out", code: 1) }
        let projectArg = project
        Task { @MainActor in
            do {
                let directory = try resolve(projectArg)
                var view = try await kind.makeView(projectDir: directory, time: timeArg, select: selectArg, preset: presetArg)
                if [SnapshotKind.windowMin, .windowFull, .windowColors, .windowAgent, .timeline, .timelineZoom, .timelineTall].contains(kind) {
                    let frames = try await TimelineFilmstrip.preload(projectDir: directory,
                        cacheDirectory: EditDayPaths().cacheDir.appendingPathComponent("posters"))
                    view = AnyView(view.environment(\.filmstripFrames, frames))
                }
                if native { try await writeNative(view, to: out, light: light) } else { try write(view, to: out, light: light) }
                exit(0)
            } catch let error as PipelineError {
                fail(error.message, code: 1)
            } catch {
                fail("\(error)", code: 1)
            }
        }
        // Keep the real main thread running the main queue: ImageRenderer and AppKit need it.
        RunLoop.main.run()
        fail("run loop ended", code: 1)
    }

    private static func resolve(_ path: String?) throws -> URL {
        if let path { return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL }
        guard let active = try ActiveProject.load(paths: EditDayPaths()) else { throw PipelineError.noActiveProject }
        return active.url
    }

    @MainActor
    private static func write(_ view: AnyView, to path: String, light: Bool) throws {
        let renderer = ImageRenderer(content: view
            .background(light ? Color(white: 0.95) : Color(white: 0.12))
            .environment(\.colorScheme, light ? .light : .dark))
        renderer.scale = 2
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw PipelineError.user("render failed")
        }
        try png.write(to: URL(fileURLWithPath: path))
    }

    @MainActor
    private static func writeNative(_ view: AnyView, to path: String, light: Bool) async throws {
        let host = NSHostingView(rootView: view.background(light ? Color(white: 0.95) : Color(white: 0.12)))
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Views load what they show in tasks.
        try await Task.sleep(for: .seconds(1))
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw PipelineError.user("render failed") }
        host.cacheDisplay(in: host.bounds, to: image)
        guard let png = image.representation(using: .png, properties: [:]) else { throw PipelineError.user("render failed") }
        try png.write(to: URL(fileURLWithPath: path))
    }

    static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data("EditDay: \(message)\n".utf8))
        exit(code)
    }
}
