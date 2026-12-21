@preconcurrency import AVFoundation
import Foundation

/// One stretch of a recorded file placed on the project timeline.
public struct AudioStitchPiece: Equatable, Sendable {
    public let file: URL
    /// Where in `file` the piece starts, in seconds.
    public let sourceStart: Double
    /// Project time the piece plays at.
    public let start: Double
    public let duration: Double
    public init(file: URL, sourceStart: Double, start: Double, duration: Double) {
        self.file = file; self.sourceStart = sourceStart; self.start = start; self.duration = duration
    }
    public var end: Double { start + duration }
}

/// Joins non-overlapping pieces into one m4a that starts at the first piece; gaps become silence.
public enum AudioStitcher {
    public static func stitch(_ pieces: [AudioStitchPiece], to output: URL) async throws {
        let pieces = pieces.sorted { $0.start < $1.start }
        guard let origin = pieces.first?.start else { throw AudioRecorderError.failed("Nothing was recorded.") }
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AudioRecorderError.failed("Cannot build the voice-over.")
        }
        let scale: CMTimeScale = 48_000
        for piece in pieces {
            let asset = AVURLAsset(url: piece.file)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let available = try await asset.load(.duration).seconds - piece.sourceStart
            let length = min(piece.duration, available)
            guard length > 0.001 else { continue }
            let end = track.timeRange.end
            var at = CMTime(seconds: piece.start - origin, preferredTimescale: scale)
            if at > end { track.insertEmptyTimeRange(CMTimeRange(start: end, end: at)) } else { at = end }
            let range = CMTimeRange(start: CMTime(seconds: piece.sourceStart, preferredTimescale: scale),
                                    duration: CMTime(seconds: length, preferredTimescale: scale))
            try track.insertTimeRange(range, of: source, at: at)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw AudioRecorderError.failed("Cannot export the voice-over.")
        }
        try? FileManager.default.removeItem(at: output)
        try await exporter.export(to: output, as: .m4a)
    }
}
