import AVFoundation
import EditDayCore
import Foundation
import UniformTypeIdentifiers

public enum MediaError: Error, Equatable, Sendable {
    case unreadable(path: String, message: String)
    case noTracks(path: String)
    case noSound(path: String)
    case io(path: String, message: String)
}

/// Probes a media file with AVFoundation.
public struct MediaProbe: Sendable {
    public static func probe(_ url: URL) async throws(MediaError) -> MediaInfo {
        let path = url.path
        // AVFoundation only says that "the operation could not be completed".
        if url.isFileURL, !FileManager.default.fileExists(atPath: path) { throw .unreadable(path: path, message: "no such file") }
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration).seconds
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !videoTracks.isEmpty || !audioTracks.isEmpty else { throw MediaError.noTracks(path: path) }

            var coded: MediaInfo.Size?
            var display: MediaInfo.Size?
            var rotation = 0
            var fps: Double?
            if let video = videoTracks.first {
                let (size, transform, rate) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
                coded = MediaInfo.Size(width: Int(size.width.rounded()), height: Int(size.height.rounded()))
                let rect = CGRect(origin: .zero, size: size).applying(transform)
                display = MediaInfo.Size(width: Int(abs(rect.width).rounded()), height: Int(abs(rect.height).rounded()))
                rotation = rotationDegrees(transform)
                if rate > 0 { fps = Double(rate) }
            }

            var sampleRate: Double?
            var channels: Int?
            if let audio = audioTracks.first {
                let formats = try await audio.load(.formatDescriptions)
                if let desc = formats.first,
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    sampleRate = asbd.mSampleRate
                    channels = Int(asbd.mChannelsPerFrame)
                }
            }
            return MediaInfo(
                duration: duration.isFinite ? duration : 0, codedSize: coded, displaySize: display,
                rotation: rotation, fps: fps, hasVideo: !videoTracks.isEmpty, hasAudio: !audioTracks.isEmpty,
                audioSampleRate: sampleRate, audioChannels: channels)
        } catch let error as MediaError {
            throw error
        } catch {
            throw MediaError.unreadable(path: path, message: notFootage(url) ?? foreignFormat(url) ?? reason(error))
        }
    }

    /// AVFoundation's own text for both is "Cannot Open".
    private static func reason(_ error: any Error) -> String {
        switch (error as? AVError)?.code {
        case .fileFormatNotRecognized: "macOS does not know this kind of file. If it is a video, its name must end in .mp4 or .mov"
        case .fileFailedToParse: "the file is damaged or was not copied completely"
        default: error.localizedDescription
        }
    }

    private static func notFootage(_ url: URL) -> String? {
        guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return nil }
        return "it is a picture, not footage. Put it over footage instead: drag it to the timeline, or use eday cutaway add"
    }

    /// What to do about a common format macOS has no reader for. AVFoundation only says "Cannot Open".
    public static func foreignFormat(_ url: URL) -> String? {
        let name = url.pathExtension.lowercased()
        guard ["mkv", "webm", "avi", "wmv", "flv", "ogv", "ogg", "opus"].contains(name) else { return nil }
        if name == "mkv" { return "macOS cannot open MKV files. Save it as MP4 first (in OBS: File > Remux Recordings)" }
        return "macOS cannot open \(name.uppercased()) files. Convert it to MP4 first"
    }

    /// Reads the duration of a local audio file for older projects without stored duration.
    public static func audioDuration(_ url: URL) -> Double? {
        let duration: Double
        if let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 {
            duration = Double(file.length) / file.processingFormat.sampleRate
        } else {
            // Movie containers can contain audio that AVAudioFile cannot open.
            let asset: any BlockingAsset = AVURLAsset(url: url)
            duration = asset.duration.seconds
        }
        return duration.isFinite && duration > 0 ? duration : nil
    }

    /// True when the transform flips the image (negative determinant), e.g. a mirrored front-camera clip.
    /// `MediaInfo` (EditDayCore) has no mirrored field, so callers that care must check the track transform themselves;
    /// `rotationDegrees` ignores the flip and reports only the rotation component.
    public static func isMirrored(_ t: CGAffineTransform) -> Bool {
        t.a * t.d - t.b * t.c < 0
    }

    /// ffprobe display-matrix rotation (counter-clockwise positive), normalized to (-180, 180].
    /// A portrait iPhone clip has preferredTransform (a=0,b=1,c=-1,d=0) and ffprobe reports -90,
    /// so rotation = -atan2(b, a).
    static func rotationDegrees(_ t: CGAffineTransform) -> Int {
        var deg = Int((-atan2(Double(t.b), Double(t.a)) * 180 / .pi).rounded())
        while deg > 180 { deg -= 360 }
        while deg <= -180 { deg += 360 }
        return deg
    }
}
