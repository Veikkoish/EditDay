import AVFoundation
import EditDayCore
import Foundation

/// Makes camera footage smaller for an archive: HEVC at the same size, rotation and timing, with the sound copied.
public enum FootageCompressor {
    /// VideoToolbox quality. 4K phone footage keeps an SSIM of about 0.98 at a third of the size or less.
    static let quality = 60
    /// A smaller saving is not worth another generation of compression (also when a restored project is archived again).
    static let worthwhile = 0.85

    /// Writes a smaller version of `file` to `output`. False, with nothing left at `output`, when the footage should stay as
    /// it is: HDR, 10-bit, transparent or unusual video, too little saved, or a result that does not match the original.
    public static func compress(_ file: URL, to output: URL, ffmpeg: URL,
                                progress: (@Sendable (Double) -> Void)? = nil) async -> Bool {
        guard ["mov", "mp4", "m4v"].contains(file.pathExtension.lowercased()), await isPlain(file),
              let info = try? await MediaProbe.probe(file), info.duration > 0 else { return false }
        let format = file.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
        let duration = info.duration
        // The rotation stays a flag of the track (`-noautorotate`), because the project describes the recorded frame.
        let arguments = ["-v", "error", "-nostdin", "-nostats", "-xerror", "-y", "-progress", "pipe:1", "-noautorotate", "-i", file.path,
                         "-map", "0:v:0", "-map", "0:a?", "-c:v", "hevc_videotoolbox", "-q:v", "\(quality)", "-tag:v", "hvc1",
                         "-fps_mode", "passthrough", "-c:a", "copy", "-map_metadata", "0", "-movflags", "+use_metadata_tags",
                         "-f", format, output.path]
        let status = try? await ProcessRunner.run(ffmpeg, arguments: arguments, logURL: nil) { data in
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("out_time_us=") {
                if let done = Double(line.dropFirst("out_time_us=".count)) { progress?(min(1, done / 1_000_000 / duration)) }
            }
        }
        if status == 0, !Task.isCancelled, size(output) > 0, Double(size(output)) < Double(size(file)) * worthwhile,
           await matches(file, info, output) { return true }
        try? FileManager.default.removeItem(at: output)
        return false
    }

    private static func size(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Opaque 8-bit SDR in H.264 or HEVC: what the encoder can give back unchanged but for detail.
    private static func isPlain(_ file: URL) async -> Bool {
        let asset = AVURLAsset(url: file)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), tracks.count == 1, let track = tracks.first,
              let (formats, traits) = try? await track.load(.formatDescriptions, .mediaCharacteristics),
              formats.count == 1, let format = formats.first,
              !traits.contains(.containsHDRVideo), !traits.contains(.containsAlphaChannel) else { return false }
        let codecs: [CMVideoCodecType] = [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC]
        guard codecs.contains(CMFormatDescriptionGetMediaSubType(format)) else { return false }
        func value(_ key: CFString) -> Any? { CMFormatDescriptionGetExtension(format, extensionKey: key) }
        let bits = (value(kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber)?.intValue ?? 8
        let fullRange = (value(kCMFormatDescriptionExtension_FullRangeVideo) as? NSNumber)?.boolValue ?? false
        return bits == 8 && !fullRange
    }

    private static func matches(_ file: URL, _ a: MediaInfo, _ output: URL) async -> Bool {
        guard let b = try? await MediaProbe.probe(output) else { return false }
        let frame = 1 / max(a.fps ?? 30, 1)
        guard a.codedSize == b.codedSize, a.displaySize == b.displaySize, a.rotation == b.rotation, a.hasAudio == b.hasAudio,
              abs(a.duration - b.duration) <= max(0.05, frame), abs((a.fps ?? 0) - (b.fps ?? 0)) < 0.5 else { return false }
        let original = AVURLAsset(url: file), smaller = AVURLAsset(url: output)
        let checks = PreviewProxyStore(directory: output.deletingLastPathComponent())
        do {
            try await checks.compatibleTracks(original, smaller, tolerance: max(0.05, frame))
            guard let track = try await original.loadTracks(withMediaType: .video).first else { return false }
            return try await checks.uprightFramesMatch(original, smaller, range: try await track.load(.timeRange))
        } catch { return false }
    }
}
