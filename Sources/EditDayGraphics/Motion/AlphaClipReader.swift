import AVFoundation
import CoreVideo
import Foundation

/// AVAssetReader `32BGRA` readback of a written alpha clip (gates b1–b4). Never ffprobe/ffmpeg: they do not decode
/// HEVC alpha reliably. The synchronous `copyNextSampleBuffer` loops run on a private dispatch queue, outside the
/// cooperative pool (Phase 3 lesson).
enum AlphaClipReader {
    private static let queue = DispatchQueue(label: "editday.motion.readback", qos: .userInitiated)

    static func readback(_ url: URL, probe: SpikeProbe, fps: Double, compareWith other: URL?)
        async throws(MotionError) -> ClipReadback
    {
        let (alpha, extensions) = try await formatInfo(url)
        let mine = try await Source.load(url)
        let theirs: Source? = if let other { try await Source.load(other) } else { nil }
        let result: Result<ClipReadback, MotionError> = await withCheckedContinuation { c in
            queue.async {
                c.resume(returning: Result { () throws(MotionError) -> ClipReadback in
                    try measure(mine, theirs, probe: probe, fps: fps, alpha: alpha, extensions: extensions)
                })
            }
        }
        return try result.get()
    }

    /// The blocking part of `readback` (runs on `queue`).
    private static func measure(_ mine: Source, _ theirs: Source?, probe: SpikeProbe, fps: Double, alpha: Bool,
                                extensions: [String]) throws(MotionError) -> ClipReadback {
        let start = Date()
        let frames = try decode(mine) { _, _ in }
        let decodeFPS = Double(frames) / max(Date().timeIntervalSince(start), 1e-6)
        var check = BarcodeCheck()
        var patches: AlphaPatches?
        try decode(mine) { n, buffer in
            _ = PixelFrames.withView(buffer) { v in
                switch probe {
                case .barcode: SpikeProbes.check(v, frame: n, fps: fps, into: &check)
                case .alpha: if n == 0 { patches = SpikeProbes.patches(v) }
                case .none: break
                }
            }
        }
        let diff: Int? = if let theirs { try compare(mine, theirs) } else { nil }
        return ClipReadback(containsAlphaChannel: alpha, formatExtensions: extensions, frames: frames,
                            decodeFPS: (decodeFPS * 10).rounded() / 10, barcode: probe == .barcode ? check : nil,
                            patches: patches, maxDiffVsOther: diff)
    }

    private static func formatInfo(_ url: URL) async throws(MotionError) -> (Bool, [String]) {
        do {
            guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
                  let desc = try await track.load(.formatDescriptions).first
            else { throw MotionError.writer("no video track in \(url.lastPathComponent)") }
            let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] ?? [:]
            let alpha = (ext[kCMFormatDescriptionExtension_ContainsAlphaChannel as String] as? Bool) ?? false
            let keys = ext.keys.filter { $0.localizedCaseInsensitiveContains("alpha") || $0.contains("Color") }
                .sorted().map { "\($0)=\(ext[$0].map { "\($0)" } ?? "")" }
            return (alpha, keys)
        } catch let error as MotionError {
            throw error
        } catch {
            throw .writer("cannot read \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// An asset and its first video track, loaded asynchronously before the blocking loops.
    /// `@unchecked Sendable`: both are immutable once loaded and are only used by the single readback body on
    /// `queue` while the caller is suspended awaiting it, so there is no concurrent access.
    struct Source: @unchecked Sendable {
        let asset: AVURLAsset
        let track: AVAssetTrack

        static func load(_ url: URL) async throws(MotionError) -> Source {
            let asset = AVURLAsset(url: url)
            do {
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw MotionError.writer("no video track in \(url.lastPathComponent)")
                }
                return Source(asset: asset, track: track)
            } catch let error as MotionError {
                throw error
            } catch {
                throw .writer("cannot read \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    private static func output(_ source: Source) throws(MotionError) -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: source.asset) } catch {
            throw .writer("reader: \(error.localizedDescription)")
        }
        let out = AVAssetReaderTrackOutput(track: source.track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        ])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw .writer("startReading: \(reader.error?.localizedDescription ?? "")") }
        return (reader, out)
    }

    @discardableResult
    static func decode(_ source: Source, _ body: (Int, CVPixelBuffer) -> Void) throws(MotionError) -> Int {
        let (reader, out) = try output(source)
        var n = 0
        while let sample = out.copyNextSampleBuffer() {
            if let buffer = CMSampleBufferGetImageBuffer(sample) {
                body(n, buffer)
                n += 1
            }
        }
        guard reader.status == .completed else { throw .writer("decode: \(reader.error?.localizedDescription ?? "")") }
        return n
    }

    private static func compare(_ a: Source, _ b: Source) throws(MotionError) -> Int {
        let (ra, oa) = try output(a)
        let (rb, ob) = try output(b)
        var worst = 0
        while let sa = oa.copyNextSampleBuffer(), let sb = ob.copyNextSampleBuffer() {
            guard let ba = CMSampleBufferGetImageBuffer(sa), let bb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let d = PixelFrames.withView(ba) { va in PixelFrames.withView(bb) { vb in SpikeProbes.maxDiff(va, vb) } }
            worst = max(worst, (d ?? nil) ?? 255)
        }
        _ = (ra, rb)
        return worst
    }
}
