import AVFoundation
import Foundation

/// Local export checks shared by the app and CLI. No external process or network access.
enum ExportValidation {
    static func requiredBytes(duration: Double, bitsPerSecond: Int) -> Int64 {
        let estimate = max(0, duration) * Double(max(0, bitsPerSecond) + 256_000) / 8 * 1.5
        guard estimate.isFinite, estimate < Double(Int64.max - 67_108_864) else { return Int64.max }
        return Int64(estimate.rounded(.up)) + 67_108_864
    }

    static func checkSpace(available: Int64?, required: Int64, path: String) throws(RenderError) {
        guard let available, available < required else { return }
        throw .writer(path: path, message: "Not enough free disk space. Free at least \(required.formatted(.byteCount(style: .file))) and try again.")
    }

    static func check(duration: Double, expected: Double, fps: Double, hasVideo: Bool,
                      hasAudio: Bool, expectsAudio: Bool, path: String) throws(RenderError) {
        let tolerance = max(0.1, 2 / max(1, fps))
        guard hasVideo, duration.isFinite, duration > 0, abs(duration - expected) <= tolerance else {
            throw .writer(path: path, message: "The exported video is incomplete or has an unexpected duration. Try exporting again.")
        }
        guard !expectsAudio || hasAudio else {
            throw .writer(path: path, message: "The exported video is missing its audio. Try exporting again.")
        }
    }

    static func checkVideo(duration: Double, expected: Double, size: CGSize, expectedSize: CGSize,
                           fps: Double, path: String) throws(RenderError) {
        guard duration.isFinite, abs(duration - expected) <= max(0.1, 2 / max(1, fps)),
              size.width > 0, size.height > 0,
              abs(size.width - expectedSize.width) < 1, abs(size.height - expectedSize.height) < 1 else {
            throw .writer(path: path, message: "The exported video has incomplete frames or an unexpected frame size. Try exporting again.")
        }
    }

    static func checkFile(_ url: URL, expected: Double, fps: Double, expectsAudio: Bool, expectedSize: CGSize) async throws(RenderError) {
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            let video = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            try check(duration: duration, expected: expected, fps: fps, hasVideo: !video.isEmpty,
                      hasAudio: !audio.isEmpty, expectsAudio: expectsAudio, path: url.path)
            if let track = video.first {
                let (range, size) = try await track.load(.timeRange, .naturalSize)
                try checkVideo(duration: range.duration.seconds, expected: expected, size: size,
                               expectedSize: expectedSize, fps: fps, path: url.path)
            }
        } catch let error as RenderError { throw error }
        catch { throw .writer(path: url.path, message: "Cannot verify the exported video: " + error.localizedDescription) }
    }
}
