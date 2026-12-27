import AppKit
import CoreVideo
import Darwin
import Foundation

/// The Phase 6 Task A harness: page → virtual-clock frames → premultiplied BGRA → HEVC with alpha, with the
/// stage probes (a1–a5 pre-encode, b1–b4 after decode). `eday motion spike` and the Graphics tests call it.
public enum MotionSpikeRunner {
    public static let backend = MotionRenderers.defaultBackend

    @MainActor
    public static func run(_ o: MotionSpikeOptions) async throws(MotionError) -> MotionSpikeReport {
        guard o.width > 0, o.height > 0, o.fps > 0, o.seconds > 0 else { throw .page("bad size, fps or seconds") }
        guard FileManager.default.fileExists(atPath: o.page.path) else { throw .page("no page at \(o.page.path)") }
        let frames = Int((o.seconds * o.fps).rounded())
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let activations = ActivationLog()
        defer { activations.stop() }
        let start = Date()
        let capture = try WebFrameCapture(host: PageHost(width: o.width, height: o.height, fps: o.fps,
                                                         duration: o.seconds), method: o.method)
        defer { capture.close() }
        try await capture.load(o.page)
        let loadSeconds = Date().timeIntervalSince(start)
        var windows = onScreenWindowCount()
        var wasFront = isFrontmost()
        let mode = CFRunLoopCopyCurrentMode(CFRunLoopGetMain()).map { $0.rawValue as String }
        let writer = try AlphaVideoWriter(url: o.output, width: o.width, height: o.height, fps: o.fps,
                                         quality: o.quality, software: o.softwareEncoder)
        var check = BarcodeCheck()
        var patches: AlphaPatches?
        var hashes: [String] = []
        var exact = 0
        var snap = (w: 0, h: 0)
        var webPeak: Int?
        if let dir = o.frameDirectory, o.dumpFrames > 0 {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for n in 0..<frames {
            if Task.isCancelled { throw .cancelled }
            if o.sleepMilliseconds > 0 { try? await Task.sleep(for: .milliseconds(o.sleepMilliseconds)) }
            let images = try await capture.frame(n, at: Double(n) / o.fps)
            snap = (images.primary.width, images.primary.height)
            if snap.w == o.width, snap.h == o.height { exact += 1 }
            let buffer = try writer.makeBuffer()
            try PixelFrames.draw(images.primary, into: buffer)
            if let white = images.overWhite {
                let w = try writer.makeBuffer()
                try PixelFrames.draw(white, into: w)
                try PixelFrames.combineDual(black: buffer, white: w)
            }
            hashes.append(PixelFrames.sha256(buffer))
            PixelFrames.withView(buffer) { v in
                switch o.probe {
                case .barcode: SpikeProbes.check(v, frame: n, fps: o.fps, into: &check)
                case .alpha: if n == 0 { patches = SpikeProbes.patches(v) }
                case .none: break
                }
            }
            if let dir = o.frameDirectory, n < min(o.dumpFrames, 10) {
                PixelFrames.writePNG(buffer, to: dir.appendingPathComponent(String(format: "frame%03d.png", n)))
            }
            try await writer.append(buffer, frame: n)
            if n % 30 == 0 { wasFront = wasFront || isFrontmost() }
            if n % 30 == 0, let pid = capture.webProcessIdentifier { webPeak = max(webPeak ?? 0, footprint(pid)) }
        }
        windows = max(windows, onScreenWindowCount())
        wasFront = wasFront || isFrontmost()
        try await writer.finish()
        if let pid = capture.webProcessIdentifier { webPeak = max(webPeak ?? 0, footprint(pid)) }
        let wall = Date().timeIntervalSince(start)
        if let file = o.hashesFile {
            try? (hashes.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: o.output.path)[.size] as? Int) ?? 0
        var report = MotionSpikeReport(
            backend: backend, method: o.method.rawValue, alphaMode: AlphaVideoWriter.alphaMode,
            runLoop: WebFrameCapture.runLoopMechanism, mainRunLoopMode: mode, frames: frames, wallSeconds: round3(wall),
            fpsAchieved: round3(Double(frames) / wall), loadSeconds: round3(loadSeconds), bytes: bytes,
            bytesPerSecond: (Double(bytes) / o.seconds).rounded(), snapshotWidth: snap.w, snapshotHeight: snap.h,
            sizeExactFrames: exact, framesDigest: digest(hashes), onScreenWindows: windows,
            activationPolicy: NSApp.activationPolicy().rawValue,
            frontmostChanged: NSWorkspace.shared.frontmostApplication?.processIdentifier != front,
            becameFrontmost: wasFront || activations.includesSelf,
            activations: activations.entries,
            peakRSSBytes: peakRSS(),
            webContentPeakFootprintBytes: webPeak,
            preEncode: o.probe == .barcode ? check : nil, preEncodePatches: patches, readback: nil)
        if o.readback {
            report.readback = try await AlphaClipReader.readback(o.output, probe: o.probe, fps: o.fps,
                                                                 compareWith: o.compareWith)
        }
        return report
    }

    static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    /// SHA-256 over the per-frame hashes (one line per frame), first 16 hex characters.
    static func digest(_ hashes: [String]) -> String {
        String(PixelFrames.sha256Hex(Data(hashes.joined(separator: "\n").utf8)).prefix(16))
    }

    @MainActor static func isFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || NSApp.isActive
    }

    /// Windows of this process that the window server reports as on screen.
    static func onScreenWindowCount() -> Int {
        let pid = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }.count
    }

    /// Peak resident set of this process (macOS `ru_maxrss` is in bytes).
    static func peakRSS() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss)
    }

    /// Lifetime peak physical footprint of another process (the WebContent process), 0 if unavailable.
    static func footprint(_ pid: Int32) -> Int {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? Int(info.ri_lifetime_max_phys_footprint) : 0
    }
}

/// Records app activations while a spike run is in progress (d2: no focus steal). Main actor only; the observer
/// is delivered on the main queue.
@MainActor
final class ActivationLog {
    private(set) var entries: [String] = []
    private(set) var includesSelf = false
    private var token: (any NSObjectProtocol)?

    init() {
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier ?? -1
            let entry = "\(app?.localizedName ?? "?") (\(pid))"
            MainActor.assumeIsolated { self?.record(entry, pid: pid) }
        }
    }

    private func record(_ entry: String, pid: Int32) {
        entries.append(entry)
        if pid == ProcessInfo.processInfo.processIdentifier { includesSelf = true }
    }

    func stop() {
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        token = nil
    }
}
