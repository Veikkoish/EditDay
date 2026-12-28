import AVFoundation
import EditDayCore
import Foundation

/// Codec + bitrate. The frame size always comes from `BuiltComposition.renderSize`
/// (final builds at 1080×1920, preview at 540×960, tests at anything).
public struct RenderPreset: Sendable, Equatable {
    public var codec: AVVideoCodecType
    public var bitsPerSecond: Int
    public init(codec: AVVideoCodecType, bitsPerSecond: Int) {
        self.codec = codec; self.bitsPerSecond = bitsPerSecond
    }
    /// HEVC ~12 Mbps (hardware encoder).
    public static let final = RenderPreset(codec: .hevc, bitsPerSecond: 12_000_000)
    /// `final` for a file of this size and rate. More pixels and frames need more, though not in proportion: 34 Mbit/s for 4K, 20 at 60 fps.
    public static func final(size: CGSize, fps: Double) -> RenderPreset {
        let more = max(1, size.width * size.height / (1080 * 1920)) * max(1, fps / 30)
        return RenderPreset(codec: final.codec, bitsPerSecond: Int((Double(final.bitsPerSecond) * pow(more, 0.75)).rounded()))
    }
    /// H.264 ~4 Mbps, meant for a 540×960 build.
    public static let preview = RenderPreset(codec: .h264, bitsPerSecond: 4_000_000)
}

public struct ExportReport: Codable, Sendable, Equatable {
    public var file: URL
    /// Output duration in seconds (the composition duration).
    public var duration: Double
    /// Composition audio before mastering (nil when the timeline has no audio).
    public var loudnessIn: Loudness?
    /// Measured from the written file.
    public var loudnessOut: Loudness?
    public var gainDB: Double
    /// Wall-clock seconds for the whole export (all passes).
    public var elapsed: Double
}

public enum Exporter {
    /// Two-pass export: (1) decode + measure + master the audio in memory, (2) compositor video + mastered audio →
    /// AVAssetWriter, then (3) measure the written file's loudness. Overwrites `url`.
    public static func export(built: BuiltComposition, timeline: RenderTimeline, to url: URL, preset: RenderPreset,
                              audio: AudioTarget, progress: (@Sendable (Double) -> Void)? = nil)
        async throws(RenderError) -> ExportReport
    {
        try await export(built: built, timeline: timeline, to: url, preset: preset, audio: audio,
                         progress: progress, mastering: DefaultMastering())
    }

    static func export(built: BuiltComposition, timeline: RenderTimeline, to url: URL, preset: RenderPreset,
                       audio: AudioTarget, progress: (@Sendable (Double) -> Void)?, mastering: any AudioMastering)
        async throws(RenderError) -> ExportReport
    {
        let clock = ContinuousClock()
        let started = clock.now
        let duration = built.duration
        guard duration > .zero else { throw .invalidTimeline("empty composition") }

        try Task.checkCancellation(or: .cancelled)
        let fm = FileManager.default
        // Replacing a folder with the video would delete everything in it.
        var folder: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue {
            throw .writer(path: url.path, message: "This is a folder. Give the name of a file.")
        }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let available = try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
            try ExportValidation.checkSpace(available: available,
                required: ExportValidation.requiredBytes(duration: duration.seconds, bitsPerSecond: preset.bitsPerSecond), path: url.path)
        } catch let error as RenderError { throw error }
        catch { throw .writer(path: url.path, message: error.localizedDescription) }
        let staging = url.deletingLastPathComponent().appendingPathComponent(".export-" + UUID().uuidString + ".mp4")
        defer { try? fm.removeItem(at: staging) }

        // Pass 1: audio.
        var mastered: AudioPass.Mastered?
        if !built.audioTracks.isEmpty {
            let frames = Int((duration.seconds * AudioPass.sampleRate).rounded())
            let raw = try await AudioPass.readFaded(built, frames: frames)
            mastered = AudioPass.master(raw, channels: built.audioChannels, target: audio, using: mastering)
        }
        try Task.checkCancellation(or: .cancelled)

        // Pass 2: video through the compositor + mastered audio → file.
        let session = try WriteSession(built: built, url: staging, preset: preset,
                                       fps: timeline.fps > 0 ? timeline.fps : built.fps, audio: mastered,
                                       progress: progress)
        try await session.run()

        try Task.checkCancellation(or: .cancelled)
        try await ExportValidation.checkFile(staging, expected: duration.seconds, fps: built.fps,
                                             expectsAudio: mastered != nil, expectedSize: built.renderSize)
        // Pass 3: loudness of what was actually written.
        var loudnessOut: Loudness?
        if mastered != nil { loudnessOut = try await mastering.measure(file: staging) }
        try Task.checkCancellation(or: .cancelled)
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: staging)
            } else { try fm.moveItem(at: staging, to: url) }
        } catch { throw .writer(path: url.path, message: error.localizedDescription) }
        progress?(1)
        let elapsed = started.duration(to: clock.now)
        return ExportReport(
            file: url, duration: duration.seconds, loudnessIn: mastered?.loudnessIn, loudnessOut: loudnessOut,
            gainDB: mastered?.gainDB ?? 0,
            elapsed: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18)
    }
}

extension Task where Success == Never, Failure == Never {
    static func checkCancellation(or error: RenderError) throws(RenderError) {
        if Task.isCancelled { throw error }
    }
}
