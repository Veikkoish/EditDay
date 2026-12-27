import Foundation

/// Motion rendering failures (interface from docs/archive/phases/06-motion.md; A2 keeps the cases).
public enum MotionError: Error, Sendable, Equatable, CustomStringConvertible {
    case unavailable(String)
    case page(String)
    case timeout(frame: Int)
    case writer(String)
    case cancelled
    /// The piece would exceed the renderer's frame cap or wall-clock budget (a page that never finishes).
    case limit(String)

    public var description: String {
        switch self {
        case .unavailable(let m): "motion backend unavailable: \(m)"
        case .page(let m): "motion page error: \(m)"
        case .timeout(let frame): "motion render timed out at frame \(frame)"
        case .writer(let m): "motion writer error: \(m)"
        case .cancelled: "motion render cancelled"
        case .limit(let m): "motion render aborted: \(m)"
        }
    }
}

/// How the transparent background is obtained (tried in this order, phase doc "Transparency methods").
public enum TransparencyMethod: String, Sendable, Codable, CaseIterable {
    /// `underPageBackgroundColor = .clear` + transparent CSS, public API only.
    case publicAPI = "public"
    /// Method 1 plus KVC `drawsBackground = false`.
    case kvc
    /// Render over black and over white: alpha = 1 − (W − B), premultiplied color = B.
    case dual
}

/// Which built-in probe the spike harness runs on each frame.
public enum SpikeProbe: String, Sendable, Codable, CaseIterable {
    case none, barcode, alpha
}

/// Options for one spike run (`eday motion spike`).
public struct MotionSpikeOptions: Sendable {
    public var page: URL
    public var output: URL
    public var width: Int
    public var height: Int
    public var fps: Double
    public var seconds: Double
    public var method: TransparencyMethod
    public var probe: SpikeProbe
    /// Real-time sleep injected between frames (gate a5).
    public var sleepMilliseconds: Int
    /// Dump the first N pre-encode frames as PNG into `frameDirectory` (≤ 10).
    public var dumpFrames: Int
    public var frameDirectory: URL?
    /// Writes one SHA-256 per pre-encode frame (hex, one per line) here (gates a4/a5).
    public var hashesFile: URL?
    /// `AVVideoQualityKey` for the HEVC-alpha encoder.
    public var quality: Double
    /// Read the written clip back (b1–b4); with `compareWith`, also the max per-channel diff to that clip (b3).
    public var readback: Bool
    public var compareWith: URL?
    /// Encode in software. Otherwise macOS picks the encoder by what is free, and two clips of the same frames can differ.
    public var softwareEncoder = false

    public init(page: URL, output: URL, width: Int, height: Int, fps: Double, seconds: Double,
                method: TransparencyMethod = .kvc, probe: SpikeProbe = .none, sleepMilliseconds: Int = 0,
                dumpFrames: Int = 0, frameDirectory: URL? = nil, hashesFile: URL? = nil, quality: Double = 0.9,
                readback: Bool = false, compareWith: URL? = nil) {
        self.page = page; self.output = output; self.width = width; self.height = height; self.fps = fps
        self.seconds = seconds; self.method = method; self.probe = probe; self.sleepMilliseconds = sleepMilliseconds
        self.dumpFrames = dumpFrames; self.frameDirectory = frameDirectory; self.hashesFile = hashesFile
        self.quality = quality; self.readback = readback; self.compareWith = compareWith
    }
}

/// Barcode probe result over a run of frames (a3 pre-encode, b3 decoded).
public struct BarcodeCheck: Codable, Sendable, Equatable {
    public var frames = 0
    /// Frames whose decoded barcode equals the frame index.
    public var barcodeOK = 0
    /// Frames whose CSS-animated square's left edge is within ±1 px of 16 + 40 t.
    public var cssOK = 0
    public var cssMaxError = 0.0
    /// Frames whose canvas bar width equals N, and whose performance.now / Date.now / rAF bars equal N.
    public var canvasOK = 0
    public var clockOK = 0
    public var firstFailure: String?
    public init() {}
}

/// Mean BGRA (as RGBA) of the five `alpha.html` patches: transparent, white, #808080, #3366CC, 50 % red.
public struct AlphaPatches: Codable, Sendable, Equatable {
    public var patches: [[Double]]
    public init(patches: [[Double]]) { self.patches = patches }
}

/// Readback of the written clip (b1–b4).
public struct ClipReadback: Codable, Sendable {
    public var containsAlphaChannel: Bool
    public var formatExtensions: [String]
    public var frames: Int
    public var decodeFPS: Double
    public var barcode: BarcodeCheck?
    public var patches: AlphaPatches?
    /// Max per-channel difference against `compareWith`, decoded frame by frame.
    public var maxDiffVsOther: Int?
}

/// One spike run: the JSON line `eday motion spike --json` prints.
public struct MotionSpikeReport: Codable, Sendable {
    public var backend: String
    public var method: String
    public var alphaMode: String
    public var runLoop: String
    /// `CFRunLoopCopyCurrentMode(main)` sampled on the main actor mid-run: non-nil means a CFRunLoop is running.
    public var mainRunLoopMode: String?
    public var frames: Int
    public var wallSeconds: Double
    public var fpsAchieved: Double
    public var loadSeconds: Double
    public var bytes: Int
    public var bytesPerSecond: Double
    public var snapshotWidth: Int
    public var snapshotHeight: Int
    public var sizeExactFrames: Int
    public var framesDigest: String
    /// d2 evidence: on-screen windows owned by this process (sampled after load and at the end), the activation
    /// policy (2 = prohibited: no Dock icon), whether this process was ever frontmost (sampled after load, every
    /// 30 frames and at the end), and whether the frontmost app changed at all (the user may switch apps).
    public var onScreenWindows: Int
    public var activationPolicy: Int
    public var frontmostChanged: Bool
    public var becameFrontmost: Bool
    /// Every app activation during the run (`NSWorkspace.didActivateApplicationNotification`), as "name (pid)".
    public var activations: [String]
    public var peakRSSBytes: Int
    public var webContentPeakFootprintBytes: Int?
    public var preEncode: BarcodeCheck?
    public var preEncodePatches: AlphaPatches?
    public var readback: ClipReadback?
}
