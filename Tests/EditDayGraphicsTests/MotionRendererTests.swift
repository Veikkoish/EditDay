import Darwin
import EditDayCore
import Foundation
import Network
import Synchronization
import Testing
import WebKit
@testable import EditDayGraphics

/// Production WebKit renderer (Phase 6 A2): output, edHost, network isolation, failure modes. Pages are written to a
/// temp folder per test; every test checks that no partial file is left behind.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor
struct MotionRendererTests {
    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-mr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A transparent page with `script` in its body; `render(t)` body is `render`.
    static func page(_ dir: URL, render: String, extra: String = "") throws -> URL {
        let html = """
            <!DOCTYPE html><html><head><style>html,body{margin:0;background:transparent;overflow:hidden}</style>
            </head><body>\(extra)<div id="box" style="position:absolute;width:20px;height:20px"></div><script>
            const h = window.edHost;
            window.ed = { duration: h.duration, fps: h.fps, width: h.width, height: h.height,
                          render(t) { \(render) } };
            </script></body></html>
            """
        let url = dir.appendingPathComponent("page.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func spec(_ page: URL, seconds: Double = 0.2) -> MotionSpec {
        MotionSpec(htmlPath: page.path, values: .object(["n": .int(7)]), cues: ["go": 0.1],
                   safeBox: NormalizedRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), backdrop: .none,
                   width: 128, height: 256, fps: 30, duration: seconds)
    }

    static func leftovers(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".mov") }
    }

    @Test func rendersAlphaClipWithHostValues() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // White 20×20 at the safe box origin, only when values and cues arrived.
        let page = try Self.page(dir, render: """
            const b = document.getElementById('box'); b.style.left = h.safeBox.x + 'px'; b.style.top = h.safeBox.y + 'px';
            b.style.background = (h.values.n === 7 && h.cues.go === 0.1 && h.backdrop === 'none') ? '#fff' : '#f00';
            """)
        let out = dir.appendingPathComponent("piece.mov")
        let progress = Locked<[Double]>([])
        let r = try await WebKitMotionRenderer().render(Self.spec(page), to: out) { p in progress.update { $0.append(p) } }
        #expect(r.frames == 6 && r.backend == "webkit-1" && r.alphaMode == "kVTAlphaChannelMode_PremultipliedAlpha")
        #expect(r.bytes > 0 && progress.value.last == 1)
        #expect(try Self.leftovers(dir) == ["piece.mov"])
        let back = try await AlphaClipReader.readback(out, probe: .none, fps: 30, compareWith: nil)
        #expect(back.containsAlphaChannel && back.frames == 6)
        let source = try await AlphaClipReader.Source.load(out)
        var box: [Double] = [], empty: [Double] = []
        try AlphaClipReader.decode(source) { n, buffer in
            guard n == 0 else { return }
            _ = PixelFrames.withView(buffer) { v in
                box = v.mean(x: 34, y: 130, w: 12, h: 12)
                empty = v.mean(x: 4, y: 4, w: 12, h: 12)
            }
        }
        #expect(box.allSatisfy { $0 >= 250 }, "safe-box square: \(box)")
        #expect(empty == [0, 0, 0, 0], "transparent corner: \(empty)")
    }

    @Test func specErrorsAreTyped() async throws {
        let renderer = WebKitMotionRenderer()
        let box = NormalizedRect.full
        #expect(throws: MotionError.self) {
            try renderer.pageURL(MotionSpec(safeBox: box, width: 64, height: 64, fps: 30, duration: 1))
        }
        #expect(throws: MotionError.self) {
            try renderer.pageURL(MotionSpec(template: "../x", safeBox: box, width: 64, height: 64, fps: 30, duration: 1))
        }
        #expect(throws: MotionError.self) {
            try renderer.pageURL(MotionSpec(htmlPath: "relative.html", safeBox: box, width: 64, height: 64, fps: 30,
                                            duration: 1))
        }
    }

    /// Fails loudly if WebKit drops the non-public `drawsBackground` setter that transparency relies on (ADR 0017).
    @Test func drawsBackgroundSelectorStillExists() {
        #expect(WebFrameCapture.supportsDrawsBackground(WKWebView()),
                "WKWebView lost (_)setDrawsBackground:; motion pieces cannot be transparent. See ADR 0017 fallback.")
    }

    @Test func networkLoadsAreBlocked() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = try await CountingServer.start()
        defer { server.stop() }
        // Positive control: the server is reachable from this process.
        _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(server.port)/probe")!)
        let control = server.count
        #expect(control >= 1, "control request did not reach the server")
        let base = "http://127.0.0.1:\(server.port)"
        let page = try Self.page(dir, render: """
            if (t === 0) { fetch('\(base)/fetch').catch(() => {}); const i = new Image(); i.src = '\(base)/img.png';
              const x = new XMLHttpRequest(); try { x.open('GET', '\(base)/xhr'); x.send(); } catch (e) {} }
            return new Promise(r => setTimeout(r, 0));
            """, extra: "<img src=\"\(base)/tag.png\"><link rel=\"stylesheet\" href=\"\(base)/s.css\">")
        _ = try await WebKitMotionRenderer().render(Self.spec(page), to: dir.appendingPathComponent("n.mov"),
                                                    progress: nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.count == control, "page reached the network: \(server.count - control) connection(s)")
    }

    /// It ends by its own timeout; the time limit is only there for a render that hangs.
    @Test(.timeLimit(.minutes(2))) func neverResolvingRenderTimesOutWithoutPartialFile() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = try Self.page(dir, render: "if (t > 0.05) { window.stuck = new Promise(() => {}); return window.stuck; }")
        let out = dir.appendingPathComponent("p.mov")
        try Data("old".utf8).write(to: out)
        // Under full-suite load WebKit's first frame can be the one that stalls, so any frame's timeout counts.
        do {
            _ = try await WebKitMotionRenderer(frameTimeout: .seconds(1)).render(Self.spec(page), to: out, progress: nil)
            Issue.record("render should have timed out")
        } catch {
            guard case .timeout = error else { Issue.record("expected a timeout, got \(error)"); return }
        }
        #expect(try Self.leftovers(dir) == ["p.mov"])
        #expect(try Data(contentsOf: out) == Data("old".utf8), "existing file must survive a failed render")
    }

    @Test func busyLoopingPageIsKilledAndTimesOut() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = try Self.page(dir, render: "if (t > 0.05) { for (;;) {} }")
        await #expect(throws: MotionError.timeout(frame: 2)) {
            try await WebKitMotionRenderer(frameTimeout: .seconds(1)).render(
                Self.spec(page), to: dir.appendingPathComponent("b.mov"), progress: nil)
        }
        #expect(try Self.leftovers(dir).isEmpty)
    }

    @Test func crashedWebContentFailsFast() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = try Self.page(dir, render: "")
        let capture = try WebFrameCapture(host: PageHost(width: 64, height: 64, fps: 30, duration: 1), method: .kvc,
                                          frameTimeout: .seconds(60))
        defer { capture.close() }
        try await capture.load(page)
        _ = try await capture.frame(0, at: 0)
        let pid = try #require(capture.webProcessIdentifier)
        kill(pid, SIGKILL)
        // The crash is noticed, instead of the frame's time running out.
        let error = await #expect(throws: MotionError.self) { _ = try await capture.frame(1, at: 1.0 / 30) }
        #expect(error != .timeout(frame: 1))
    }

    @Test func cancellationLeavesNoFile() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = try Self.page(dir, render: "")
        let out = dir.appendingPathComponent("c.mov")
        let task = Task { @MainActor in
            try await WebKitMotionRenderer().render(Self.spec(page, seconds: 300), to: out, progress: nil)
        }
        try await Task.sleep(for: .milliseconds(800))
        task.cancel()
        let result = await task.result
        #expect(throws: MotionError.cancelled) { try result.get() }
        #expect(try Self.leftovers(dir).isEmpty)
    }
}

/// A tiny lock box for values written from `@Sendable` callbacks.
final class Locked<T: Sendable>: Sendable {
    private let m: Mutex<T>
    init(_ value: T) { m = Mutex(value) }
    var value: T { m.withLock { $0 } }
    func update(_ body: (inout T) -> Void) { m.withLock { body(&$0) } }
}

/// A localhost TCP listener that counts connections (network-isolation test).
final class CountingServer: Sendable {
    private let listener: NWListener
    private let connections: Locked<Int>
    let port: UInt16

    private init(listener: NWListener, connections: Locked<Int>, port: UInt16) {
        self.listener = listener; self.connections = connections; self.port = port
    }

    var count: Int { connections.value }

    static func start() async throws -> CountingServer {
        let listener = try NWListener(using: .tcp, on: .any)
        let ready = AsyncStream<UInt16?>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.continuation.yield(listener.port?.rawValue)
            case .failed, .cancelled: ready.continuation.yield(nil)
            default: break
            }
        }
        let connections = Locked(0)
        listener.newConnectionHandler = { connection in
            connections.update { $0 += 1 }
            connection.start(queue: .global())
            let body = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(body.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
        listener.start(queue: .global())
        var port: UInt16?
        for await p in ready.stream { port = p; break }
        return CountingServer(listener: listener, connections: connections, port: try #require(port))
    }

    func stop() { listener.cancel() }
}
